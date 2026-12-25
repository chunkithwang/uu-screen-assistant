package main

import (
	"bytes"
	"encoding/json"
	"io"
	"net"
	"testing"
)

func TestSize(t *testing.T) {
	for _, f := range [][]byte{nil, []byte("UUS"), frame(9999, 1080), frame(600, 360), frame(1920, 0), []byte("bad magic")} {
		if _, _, err := readFrame(bytes.NewReader(f)); err == nil {
			t.Fatal("invalid size accepted")
		}
	}
	w, h, err := readFrame(bytes.NewReader(frame(1440, 900)))
	if err != nil || w != 1440 || h != 900 {
		t.Fatal("size")
	}
}
func TestIdentity(t *testing.T) {
	for _, id := range []string{"", "different", "selected"} {
		var out bytes.Buffer
		b := bridge{role: "receive", selected: "selected", addresses: map[string]string{"selected": "100.64.0.1", "different": "100.64.0.2"}, out: json.NewEncoder(&out)}
		a, c := net.Pipe()
		done := make(chan struct{})
		go func() { b.receive(c, id); close(done) }()
		a.Write(frame(1920, 1080))
		var ack [1]byte
		a.Read(ack[:])
		a.Close()
		<-done
		if (out.Len() > 0) != (id == "selected") || (ack[0] == 1) != (id == "selected") {
			t.Fatal(id)
		}
		b.addresses = nil
		if b.allowed(id) {
			t.Fatal("disconnected")
		}
	}
}

func TestTransitionFeedback(t *testing.T) {
	for _, change := range []bool{false, true} {
		a, c := net.Pipe()
		var buf bytes.Buffer
		b := bridge{role: "receive", selected: "p", addresses: map[string]string{"p": "100.64.0.1"}, out: json.NewEncoder(&buf), replies: make(chan command, 4)}
		go b.receive(c, "p")
		a.Write(frame(1920, 1080))
		var ack [1]byte
		if _, err := a.Read(ack[:]); err != nil || ack[0] != 1 {
			t.Fatal("ack")
		}
		b.replies <- command{Peer: "p", Request: 20, Phase: "begin"}
		if change {
			b.replies <- command{Peer: "p", Request: 1, Phase: "begin"}
		}
		b.replies <- command{Peer: "p", Request: 1, Phase: "end"}
		n, _ := a.Read(ack[:])
		if (n == 1 && ack[0] == 2) != change {
			t.Fatal("incorrect transition")
		}
		if n, _ := a.Read(ack[:]); n != 0 {
			t.Fatal("unexpected event")
		}
		a.Close()
	}
}

func TestModeFeedback(t *testing.T) {
	for _, tc := range []struct {
		data []byte
		mode bool
	}{
		{[]byte{1}, false}, {[]byte{1, 2}, false}, {[]byte{1, 3, 1}, false},
		{[]byte{1, 3, 0, 0, 0, 0}, false}, {[]byte{1, 3, 7, 128, 4, 56}, true}, {[]byte{1, 2, 3, 7, 128, 4, 56}, true},
	} {
		var out bytes.Buffer
		b := bridge{role: "send", selected: "p", addresses: map[string]string{"p": "100.64.0.1"}, out: json.NewEncoder(&out)}
		if !b.feedback(bytes.NewReader(tc.data), command{Peer: "p", Request: 3, Width: 1893, Height: 1028}) {
			t.Fatal("missing ack")
		}
		if bytes.Contains(out.Bytes(), []byte(`"Kind":"mode"`)) != tc.mode {
			t.Fatal(tc.data)
		}
		if bytes.Contains(out.Bytes(), []byte(`"Kind":"begin"`)) != bytes.Contains(out.Bytes(), []byte(`"Kind":"end"`)) {
			t.Fatal("overlay left open")
		}
	}
}

// The old controller changes the UU window on byte 3. This receiver must
// never send it, with or without a transition.
func TestReportNeverRequestsLegacyWindowResize(t *testing.T) {
	for _, change := range []bool{false, true} {
		a, c := net.Pipe()
		b := bridge{role: "receive", selected: "p", addresses: map[string]string{"p": "100.64.0.1"}, out: json.NewEncoder(io.Discard), replies: make(chan command, 2)}
		if change {
			b.replies <- command{Peer: "p", Request: 1, Phase: "begin"}
		}
		b.replies <- command{Peer: "p", Request: 1, Phase: "end", Width: 1293, Height: 808}
		go b.receive(c, "p")
		a.Write(frame(1293, 808))
		data, err := io.ReadAll(a)
		a.Close()
		expect := []byte{1}
		if change {
			expect = append(expect, 2)
		}
		expect = append(expect, 4, 5, 13, 3, 40)
		if err != nil || !bytes.Equal(data, expect) {
			t.Fatal("unsafe reply", data, err)
		}
	}
}
