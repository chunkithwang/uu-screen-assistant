//go:build integration

package main

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net"
	"net/http/httptest"
	"strings"
	"tailscale.com/derp/derpserver"
	"tailscale.com/tailcfg"
	"tailscale.com/tsnet"
	"tailscale.com/tstest/integration/testcontrol"
	"tailscale.com/types/key"
	"tailscale.com/types/logger"
	"testing"
	"time"
)

// Two temporary userspace nodes with a loopback-only test coordination server.
func TestEmbeddedNetwork(t *testing.T) {
	relay := derpserver.New(key.NewNode(), logger.Discard)
	t.Cleanup(func() { relay.Close() })
	tls := httptest.NewTLSServer(derpserver.Handler(relay))
	t.Cleanup(tls.Close)
	endpoint := &tailcfg.DERPNode{RegionID: 1, Name: "local1", HostName: "127.0.0.1", IPv4: "127.0.0.1", IPv6: "none", STUNPort: -1, DERPPort: tls.Listener.Addr().(*net.TCPAddr).Port, InsecureForTests: true}
	region := &tailcfg.DERPRegion{RegionID: 1, RegionCode: "local", Nodes: []*tailcfg.DERPNode{endpoint}}
	ctrl := &testcontrol.Server{AllOnline: true, DERPMap: &tailcfg.DERPMap{Regions: map[tailcfg.DERPRegionID]*tailcfg.DERPRegion{1: region}}}
	ctrl.HTTPTestServer = httptest.NewUnstartedServer(ctrl)
	ctrl.HTTPTestServer.Start()
	t.Cleanup(ctrl.HTTPTestServer.Close)
	ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer cancel()
	makeNode := func(name string) (*bridge, string) {
		s := &tsnet.Server{Dir: t.TempDir(), ControlURL: ctrl.HTTPTestServer.URL, Hostname: "uu-screen-" + name, UserLogf: logger.Discard}
		t.Cleanup(func() { s.Close() })
		st, err := s.Up(ctx)
		if err != nil {
			t.Fatal(err)
		}
		cli, err := s.LocalClient()
		if err != nil {
			t.Fatal(err)
		}
		return &bridge{srv: s, client: cli, out: json.NewEncoder(io.Discard)}, string(st.Self.ID)
	}
	a, aid := makeNode("aaaaaaaa")
	b, bid := makeNode("bbbbbbbb")
	a.role, b.role = "send", "receive"
	a.selected = bid
	b.selected = aid
	for {
		a.status()
		b.status()
		if a.allowed(bid) && b.allowed(aid) {
			break
		}
		if ctx.Err() != nil {
			t.Fatal("peers not found")
		}
		time.Sleep(200 * time.Millisecond)
	}
	l, err := b.srv.Listen("tcp", ":"+port)
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	b.replies = make(chan command, 4)
	var events bytes.Buffer
	a.out = json.NewEncoder(&events)
	b.replies <- command{Peer: aid, Request: 1, Phase: "begin"}
	b.replies <- command{Peer: aid, Request: 1, Phase: "end", Width: 1920, Height: 1080}
	go b.serve(l)
	cmd := command{Peer: bid, Request: 73, Width: 1893, Height: 1028}
	if !a.send(cmd) {
		t.Fatal("handshake or size frame failed")
	}
	if !strings.Contains(events.String(), `"Kind":"begin"`) || !strings.Contains(events.String(), `"Kind":"end"`) {
		t.Fatal("transition feedback missing")
	}
	var mode event
	d := json.NewDecoder(&events)
	for d.Decode(&mode) == nil {
		if mode.Kind == "mode" {
			break
		}
	}
	if mode.Kind != "mode" || mode.Request != 73 || mode.ModeWidth != 1920 || mode.ModeHeight != 1080 || mode.Width != 1893 || mode.Height != 1028 {
		t.Fatal("wrong mode for viewport", mode)
	}
	events.Reset()
	b.mu.Lock()
	b.role = "send"
	b.mu.Unlock()
	if a.send(cmd) {
		t.Fatal("sender accepted a resize")
	}
	b.mu.Lock()
	b.role = "receive"
	b.mu.Unlock()
	b.replies <- command{Peer: aid, Request: 2, Phase: "end"}
	if !a.send(cmd) {
		t.Fatal("receiver did not resume")
	}
	if events.Len() > 0 {
		t.Fatal("same mode generated a transition")
	}
	b.mu.Lock()
	b.selected = ""
	b.mu.Unlock()
	if a.send(cmd) {
		t.Fatal("cleared pairing still accepted")
	}
}
