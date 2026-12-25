// TailBridge is a private child of the macOS panel. Its only local transport
// is stdin/stdout. TCP is served by tsnet, never by the host network stack.
package main

import (
	"bufio"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"syscall"
	"time"

	"tailscale.com/client/local"
	"tailscale.com/tsnet"
)

const port = "42036"

type command struct {
	Peer, Role, Phase string
	Request           uint64
	Width, Height     int
	Logout            bool
}
type peer struct {
	ID, Name string
	Online   bool
}
type event struct {
	Kind                   string
	Request                uint64
	State, Login, Name, ID string
	Peers                  []peer
	Width, Height          int
	ModeWidth, ModeHeight  int
}
type bridge struct {
	srv            *tsnet.Server
	client         *local.Client
	mu             sync.Mutex
	selected, role string
	addresses      map[string]string
	out            *json.Encoder
	replies        chan command
	sequence       uint64
}

func (b *bridge) emit(e event) {
	b.mu.Lock()
	defer b.mu.Unlock()
	_ = b.out.Encode(e)
}
func (b *bridge) allowed(id string) bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	return id != "" && b.selected == id && b.addresses[id] != ""
}
func (b *bridge) permitted(id, role string) bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	return id != "" && id == b.selected && b.role == role && b.addresses[id] != ""
}
func (b *bridge) identify(addr string) string {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	who, err := b.client.WhoIs(ctx, addr)
	if err != nil || who == nil || who.Node == nil {
		return ""
	}
	return string(who.Node.StableID)
}
func valid(w, h int) bool { return w >= 640 && w <= 8192 && h >= 360 && h <= 8192 }
func frame(w, h int) []byte {
	buf := []byte{'U', 'U', 'S', 1, 0, 0, 0, 0}
	binary.BigEndian.PutUint16(buf[4:], uint16(w))
	binary.BigEndian.PutUint16(buf[6:], uint16(h))
	return buf
}
func readFrame(r io.Reader) (int, int, error) {
	var data [8]byte
	if _, err := io.ReadFull(r, data[:]); err != nil {
		return 0, 0, err
	}
	w, h := int(binary.BigEndian.Uint16(data[4:])), int(binary.BigEndian.Uint16(data[6:]))
	if string(data[:4]) != "UUS\x01" || !valid(w, h) {
		return 0, 0, errors.New("invalid frame")
	}
	return w, h, nil
}
func (b *bridge) receive(c net.Conn, id string) {
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(6 * time.Second))
	if !b.permitted(id, "receive") {
		return
	}
	w, h, err := readFrame(c)
	if err != nil || !b.permitted(id, "receive") {
		return
	}
	b.mu.Lock()
	b.sequence++
	req := b.sequence
	b.mu.Unlock()
	b.emit(event{Kind: "size", ID: id, Width: w, Height: h, Request: req})
	// ACK remains compatible with 1.1. Optional subsequent bytes describe this
	// request only. EOF, disconnects and timeouts must always clear the overlay.
	if _, err := c.Write([]byte{1}); err != nil || b.replies == nil {
		return
	}
	timer := time.NewTimer(3500 * time.Millisecond)
	defer timer.Stop()
	started := false
	for {
		select {
		case <-timer.C:
			return
		case reply := <-b.replies:
			if reply.Request != req || reply.Peer != id {
				continue
			}
			if reply.Phase == "end" {
				// Code 3 triggered local window writes on 1.2.1/1.2.2.
				// Use 4 for display-only feedback; legacy senders ignore it.
				if valid(reply.Width, reply.Height) && b.permitted(id, "receive") {
					_, _ = c.Write(append([]byte{4}, frame(reply.Width, reply.Height)[4:]...))
				}
				return
			}
			if reply.Phase == "begin" && !started && b.permitted(id, "receive") {
				started = true
				_ = c.SetDeadline(time.Now().Add(5 * time.Second))
				if !timer.Stop() {
					select {
					case <-timer.C:
					default:
					}
				}
				timer.Reset(4500 * time.Millisecond)
				if _, err := c.Write([]byte{2}); err != nil {
					return
				}
			}
		}
	}
}
func (b *bridge) serve(listener net.Listener) {
	for {
		c, err := listener.Accept()
		if err != nil {
			return
		}
		b.receive(c, b.identify(c.RemoteAddr().String()))
	}
}
func (b *bridge) send(cmd command) bool {
	if !valid(cmd.Width, cmd.Height) || !b.permitted(cmd.Peer, "send") {
		return false
	}
	b.mu.Lock()
	addr := b.addresses[cmd.Peer]
	b.mu.Unlock()
	if addr == "" {
		return false
	}
	ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
	defer cancel()
	c, err := b.srv.Dial(ctx, "tcp", net.JoinHostPort(addr, port))
	if err != nil {
		return false
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(8 * time.Second))
	if b.identify(c.RemoteAddr().String()) != cmd.Peer || !b.permitted(cmd.Peer, "send") {
		return false
	}
	if _, err = c.Write(frame(cmd.Width, cmd.Height)); err != nil {
		return false
	}
	return b.feedback(c, cmd)
}
func (b *bridge) feedback(c io.Reader, cmd command) bool {
	var ack [1]byte
	if _, err := io.ReadFull(c, ack[:]); err != nil || ack[0] != 1 {
		return false
	}
	e := event{ID: cmd.Peer, Request: cmd.Request, Width: cmd.Width, Height: cmd.Height}
	_, err := io.ReadFull(c, ack[:])
	if err == nil && ack[0] == 2 && b.permitted(cmd.Peer, "send") {
		e.Kind = "begin"
		b.emit(e)
		_, err = io.ReadFull(c, ack[:])
		e.Kind = "end"
		b.emit(e)
	}
	if err == nil && (ack[0] == 3 || ack[0] == 4) {
		var raw [4]byte
		if _, err := io.ReadFull(c, raw[:]); err == nil && b.permitted(cmd.Peer, "send") {
			e.ModeWidth, e.ModeHeight = int(binary.BigEndian.Uint16(raw[:2])), int(binary.BigEndian.Uint16(raw[2:]))
			if valid(e.ModeWidth, e.ModeHeight) {
				e.Kind = "mode"
				b.emit(e)
			}
		}
	}
	return true
}
func (b *bridge) status() bool {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	s, err := b.client.Status(ctx)
	e := event{Kind: "status", State: "Offline", Name: b.srv.Hostname}
	addresses := map[string]string{}
	if err == nil && s != nil {
		e.State = s.BackendState
		if e.State == "NeedsLogin" || e.State == "Starting" {
			e.Login = s.AuthURL
		}
		if e.State == "Running" {
			for _, p := range s.Peer {
				if p == nil || p.ID == "" || !strings.HasPrefix(p.HostName, "uu-screen-") {
					continue
				}
				for _, ip := range p.TailscaleIPs {
					if !ip.Is4() || !netip.MustParsePrefix("100.64.0.0/10").Contains(ip) {
						continue
					}
					id := string(p.ID)
					e.Peers = append(e.Peers, peer{id, p.HostName, p.Online})
					if p.Online {
						addresses[id] = ip.String()
					}
					break
				}
			}
			sort.Slice(e.Peers, func(i, j int) bool { return e.Peers[i].Name < e.Peers[j].Name })
		}
	}
	b.mu.Lock()
	b.addresses = addresses
	b.mu.Unlock()
	b.emit(e)
	return e.State == "Running"
}
func (b *bridge) run() {
	// Start reading before login, so closing the panel also cancels pending login.
	input := make(chan command)
	go func() {
		defer close(input)
		scan := bufio.NewScanner(os.Stdin)
		for scan.Scan() {
			var cmd command
			if json.Unmarshal(scan.Bytes(), &cmd) == nil {
				input <- cmd
			}
		}
	}()
	tick := time.NewTicker(3 * time.Second)
	defer tick.Stop()
	var listener net.Listener
	defer func() {
		if listener != nil {
			listener.Close()
		}
	}()
	ready := b.status()
	pending := make(chan command, 1)
	go func() {
		for cmd := range pending {
			result := "failed"
			if b.send(cmd) {
				result = "sent"
			}
			b.emit(event{Kind: result, ID: cmd.Peer, Request: cmd.Request, Width: cmd.Width, Height: cmd.Height})
		}
	}()
	defer close(pending)
	for {
		select {
		case cmd, ok := <-input:
			if !ok {
				return
			}
			if cmd.Phase != "" {
				select {
				case b.replies <- cmd:
				default:
				}
				continue
			}
			if cmd.Logout {
				b.mu.Lock()
				b.selected = ""
				b.mu.Unlock()
				ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
				err := b.client.Logout(ctx)
				cancel()
				if err == nil {
					b.emit(event{Kind: "loggedOut"})
					return
				}
				b.emit(event{Kind: "logoutFailed"})
				continue
			}
			b.mu.Lock()
			b.selected, b.role = cmd.Peer, cmd.Role
			b.mu.Unlock()
			if cmd.Role == "send" && ready && valid(cmd.Width, cmd.Height) {
				select {
				case <-pending:
				default:
				}
				pending <- cmd
			}
		case <-tick.C:
			ready = b.status()
		}
		b.mu.Lock()
		enabled := ready && b.role == "receive" && b.selected != "" && b.addresses[b.selected] != ""
		b.mu.Unlock()
		if enabled && listener == nil {
			l, err := b.srv.Listen("tcp", ":"+port)
			if err != nil {
				b.emit(event{Kind: "listenFailed"})
				continue
			}
			listener = l
			go b.serve(l)
		} else if !enabled && listener != nil {
			listener.Close()
			listener = nil
		}
	}
}
func main() {
	if len(os.Args) != 3 || os.Args[1] != "auto" || !regexp.MustCompile("^uu-screen-[a-f0-9]{8}$").MatchString(os.Args[2]) {
		os.Exit(2)
	}
	syscall.Umask(0077)
	home, err := os.UserHomeDir()
	if err != nil {
		os.Exit(3)
	}
	dir := filepath.Join(home, "Library", "Application Support", "UUDisplayGuard", "Tailnet")
	if os.MkdirAll(dir, 0700) != nil || os.Chmod(dir, 0700) != nil {
		os.Exit(3)
	}
	lock, err := os.OpenFile(filepath.Join(dir, "instance.lock"), os.O_CREATE|os.O_RDWR, 0600)
	if err != nil || syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB) != nil {
		os.Exit(4)
	}
	defer lock.Close()
	for _, key := range os.Environ() {
		if strings.HasPrefix(key, "TS_") {
			os.Unsetenv(strings.SplitN(key, "=", 2)[0])
		}
	}
	srv := &tsnet.Server{Dir: dir, Hostname: os.Args[2], UserLogf: func(string, ...any) {}}
	if srv.Start() != nil {
		os.Exit(5)
	}
	defer srv.Close()
	client, err := srv.LocalClient()
	if err != nil {
		return
	}
	b := bridge{srv: srv, client: client, out: json.NewEncoder(os.Stdout), replies: make(chan command, 8)}
	b.run()
}
