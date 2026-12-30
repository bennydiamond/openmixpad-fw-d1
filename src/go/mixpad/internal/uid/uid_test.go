package uid

import (
	"bufio"
	"context"
	"encoding/json"
	"net"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestUIDaemonNavigateAndBroadcast(t *testing.T) {
	sockDir := t.TempDir()
	sockPath := filepath.Join(sockDir, "test_ui.sock")

	var lastNavigated string
	d := New(Options{
		UnixPath: sockPath,
		TCPAddr:  "127.0.0.1:0", // random ephemeral port
		OnNavigated: func(cmd string) {
			lastNavigated = cmd
		},
	})

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	go d.Run(ctx)
	time.Sleep(50 * time.Millisecond)

	// Connect a mock UI client
	conn, err := net.Dial("unix", sockPath)
	if err != nil {
		t.Fatalf("failed to connect to unix socket: %v", err)
	}
	defer conn.Close()

	time.Sleep(50 * time.Millisecond)
	if d.st.ConnectedClients != 1 {
		t.Fatalf("expected 1 connected client, got %d", d.st.ConnectedClients)
	}

	scanner := bufio.NewScanner(conn)

	// Initial greeting from daemon
	if !scanner.Scan() {
		t.Fatalf("expected initial greeting on client socket")
	}
	var initMsg map[string]any
	if err := json.Unmarshal([]byte(scanner.Text()), &initMsg); err != nil {
		t.Fatalf("failed to parse initial message: %v", err)
	}
	if initMsg["cmd"] != "set_entity_name" || initMsg["name"] != "Living Room" {
		t.Fatalf("unexpected initial greeting: %v", initMsg)
	}

	// 1. Send navigate "home"
	if err := d.Navigate("home"); err != nil {
		t.Fatalf("Navigate home failed: %v", err)
	}
	if lastNavigated != "home" {
		t.Fatalf("expected lastNavigated home, got %s", lastNavigated)
	}

	// Read message from client
	if !scanner.Scan() {
		t.Fatalf("expected message on client socket")
	}
	var msg map[string]any
	if err := json.Unmarshal([]byte(scanner.Text()), &msg); err != nil {
		t.Fatalf("failed to parse client message: %v", err)
	}
	if msg["cmd"] != "navigate" || msg["target"] != "home" {
		t.Fatalf("unexpected message payload: %v", msg)
	}

	// 2. Client sends state back
	clientState := `{"type":"state","page":2,"notifications":true,"settings":false}` + "\n"
	if _, err := conn.Write([]byte(clientState)); err != nil {
		t.Fatalf("failed to write client state: %v", err)
	}

	time.Sleep(50 * time.Millisecond)
	snap := d.Snapshot()
	if snap["CurrentPage"].Value().(uint32) != 2 {
		t.Fatalf("expected page 2, got %v", snap["CurrentPage"].Value())
	}
	if snap["NotificationsOpen"].Value().(bool) != true {
		t.Fatalf("expected notifications open")
	}

	// 3. Test Button Action hook
	d.st.ListenButton = true
	d.HandleButtonAction("double_click", 200)
	if lastNavigated != "next" {
		t.Fatalf("expected double click to trigger next, got %s", lastNavigated)
	}
}

func TestUIDaemonRebootCommand(t *testing.T) {
	sockDir := t.TempDir()
	sockPath := filepath.Join(sockDir, "test_ui_reboot.sock")

	var rebooted atomic.Bool
	d := New(Options{
		UnixPath: sockPath,
		RebootFn: func() error {
			rebooted.Store(true)
			return nil
		},
	})

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go d.Run(ctx)
	time.Sleep(50 * time.Millisecond)

	conn, err := net.Dial("unix", sockPath)
	if err != nil {
		t.Fatalf("failed to connect: %v", err)
	}
	defer conn.Close()

	if _, err := conn.Write([]byte(`{"cmd":"reboot"}` + "\n")); err != nil {
		t.Fatalf("write failed: %v", err)
	}

	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		if rebooted.Load() {
			return
		}
		time.Sleep(25 * time.Millisecond)
	}
	t.Fatal("expected reboot callback to run after {\"cmd\":\"reboot\"}")
}

func TestUIDaemonCameraStreamRequest(t *testing.T) {
	sockPath := filepath.Join(t.TempDir(), "test_ui_camera.sock")
	got := make(chan string, 4)
	d := New(Options{UnixPath: sockPath, OnCameraStream: func(id string) { got <- id }})

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go d.Run(ctx)
	time.Sleep(50 * time.Millisecond)

	conn, err := net.Dial("unix", sockPath)
	if err != nil {
		t.Fatalf("failed to connect: %v", err)
	}
	defer conn.Close()

	// A request without an entity does nothing; one with an entity is passed on.
	for _, line := range []string{`{"cmd":"camera_stream"}`, `{"cmd":"camera_stream","entity_id":"  "}`, `{"cmd":"camera_stream","entity_id":"camera.door"}`} {
		if _, err := conn.Write([]byte(line + "\n")); err != nil {
			t.Fatalf("write failed: %v", err)
		}
	}
	select {
	case id := <-got:
		if id != "camera.door" {
			t.Fatalf("entity = %q, want camera.door", id)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("the camera stream request was not passed on")
	}
	select {
	case id := <-got:
		t.Fatalf("an empty request was passed on as %q", id)
	case <-time.After(100 * time.Millisecond):
	}
}

func TestUIDaemonForwardsDimmerMode(t *testing.T) {
	sockPath := filepath.Join(t.TempDir(), "mode_ui.sock")
	d := New(Options{UnixPath: sockPath, TCPAddr: "127.0.0.1:0"})
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go d.Run(ctx)
	time.Sleep(50 * time.Millisecond)

	read := func(sc *bufio.Scanner, conn net.Conn) map[string]any {
		t.Helper()
		_ = conn.SetReadDeadline(time.Now().Add(2 * time.Second))
		if !sc.Scan() {
			t.Fatalf("expected a message on the client socket: %v", sc.Err())
		}
		var m map[string]any
		if err := json.Unmarshal([]byte(sc.Text()), &m); err != nil {
			t.Fatal(err)
		}
		return m
	}

	conn, err := net.Dial("unix", sockPath)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	sc := bufio.NewScanner(conn)

	// Mode is unknown until configd reports it, so the greeting does not claim one.
	if greeting := read(sc, conn); greeting["cmd"] != "set_entity_name" || greeting["mode"] != nil {
		t.Fatalf("greeting before the mode is known = %v", greeting)
	}

	// A mode change made from the web UI / API reaches the running UI.
	d.SetMode("switch")
	if m := read(sc, conn); m["cmd"] != "set_entity_name" || m["mode"] != "switch" || m["name"] != "Living Room" {
		t.Fatalf("mode broadcast = %v", m)
	}

	// Repeated and invalid modes produce nothing.
	d.SetMode("switch")
	d.SetMode("bogus")
	d.SetMode("")
	d.SetMode("dimmer")
	if m := read(sc, conn); m["mode"] != "dimmer" {
		t.Fatalf("expected the next message to be the dimmer change, got %v", m)
	}

	// A UI that connects later is told the current mode straight away.
	late, err := net.Dial("unix", sockPath)
	if err != nil {
		t.Fatal(err)
	}
	defer late.Close()
	if m := read(bufio.NewScanner(late), late); m["mode"] != "dimmer" {
		t.Fatalf("late client greeting = %v, want mode dimmer", m)
	}

	// Setting and clearing the icon SVG broadcasts to connected clients and greets new ones.
	d.SetIconSVG("M3 13.5L11 2.03V13.5H3Z")
	if m := read(sc, conn); m["icon_svg"] != "M3 13.5L11 2.03V13.5H3Z" {
		t.Fatalf("icon_svg broadcast = %v", m)
	}
	d.SetIconSVG("M3 13.5L11 2.03V13.5H3Z") // repeated: no duplicate broadcast
	d.SetIconSVG("")
	if m := read(sc, conn); m["icon_svg"] != "" {
		t.Fatalf("cleared icon_svg broadcast = %v", m)
	}

	// Layout updates broadcast as JSON array and are replayed to new clients.
	d.SetLayoutPages(`[{"id":"p1","title":"Favs","layout":"split_2","slots":[]}]`)
	if m := read(sc, conn); m["cmd"] != "set_layout" {
		t.Fatalf("layout broadcast = %v", m)
	}
}

func TestUIDaemonPreviewWidgetBroadcastsAndClears(t *testing.T) {
	sockPath := filepath.Join(t.TempDir(), "test_ui_preview.sock")
	d := New(Options{UnixPath: sockPath})

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go d.Run(ctx)
	time.Sleep(50 * time.Millisecond)

	conn, err := net.Dial("unix", sockPath)
	if err != nil {
		t.Fatalf("failed to connect: %v", err)
	}
	defer conn.Close()
	time.Sleep(100 * time.Millisecond) // the daemon registers a client after it accepts the connection
	dec := json.NewDecoder(bufio.NewReader(conn))
	// The daemon greets a new client with its state; read until the message wanted.
	next := func(want string) map[string]any {
		t.Helper()
		_ = conn.SetReadDeadline(time.Now().Add(2 * time.Second))
		for {
			var m map[string]any
			if err := dec.Decode(&m); err != nil {
				t.Fatalf("no %s message: %v", want, err)
			}
			if m["cmd"] == want {
				return m
			}
		}
	}

	if err := d.PreviewWidget(`{"entity_id":"openmixpad.light","widget_type":"local_control","size":"small"}`, ""); err != nil {
		t.Fatalf("PreviewWidget: %v", err)
	}
	m := next("preview_widget")
	slot, _ := m["slot"].(map[string]any)
	if slot["widget_type"] != "local_control" || slot["entity_id"] != "openmixpad.light" || slot["size"] != "small" {
		t.Fatalf("preview slot = %v", m["slot"])
	}
	if _, has := m["entities"]; has {
		t.Errorf("no entity was given, yet the message has %v", m["entities"])
	}
	// The state of the entity the draft shows travels with it.
	if err := d.PreviewWidget(`{"widget_type":"ha_sensor","entity_id":"sensor.a"}`, `{"sensor.a":{"entity_id":"sensor.a","state":"14"}}`); err != nil {
		t.Fatalf("PreviewWidget with an entity: %v", err)
	}
	m = next("preview_widget")
	ents, _ := m["entities"].(map[string]any)
	if a, _ := ents["sensor.a"].(map[string]any); a["state"] != "14" {
		t.Fatalf("preview entities = %v", m["entities"])
	}
	if err := d.PreviewWidget(`{"widget_type":"ha_sensor"}`, "[1]"); err == nil {
		t.Error("expected entities that are not an object to be refused")
	}
	if err := d.PreviewWidget("  ", ""); err != nil {
		t.Fatalf("clearing: %v", err)
	}
	next("preview_clear")
	if err := d.PreviewWidget("not json", ""); err == nil {
		t.Error("expected invalid JSON to be refused")
	}
	if err := d.PreviewWidget(strings.Repeat("x", 5000), ""); err == nil {
		t.Error("expected an oversize widget to be refused")
	}
}

func TestUIDaemonSendsTheLCDsLanguage(t *testing.T) {
	sockPath := filepath.Join(t.TempDir(), "test_ui_lang.sock")
	d := New(Options{UnixPath: sockPath})
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go d.Run(ctx)
	time.Sleep(50 * time.Millisecond)

	// A client reads its connection in the background, so that waiting for a message never breaks the decoder.
	type client struct {
		conn net.Conn
		msgs chan map[string]any
	}
	dial := func() *client {
		conn, err := net.Dial("unix", sockPath)
		if err != nil {
			t.Fatal(err)
		}
		c := &client{conn: conn, msgs: make(chan map[string]any, 64)}
		go func() {
			dec := json.NewDecoder(conn)
			for {
				var m map[string]any
				if dec.Decode(&m) != nil {
					return
				}
				c.msgs <- m
			}
		}()
		t.Cleanup(func() { conn.Close() })
		return c
	}
	next := func(c *client) map[string]any {
		t.Helper()
		deadline := time.After(2 * time.Second)
		for {
			select {
			case m := <-c.msgs:
				if m["cmd"] == "set_strings" {
					return m
				}
			case <-deadline:
				t.Fatal("no set_strings message")
			}
		}
	}
	none := func(c *client, what string) {
		t.Helper()
		deadline := time.After(300 * time.Millisecond)
		for {
			select {
			case m := <-c.msgs:
				if m["cmd"] == "set_strings" {
					t.Fatalf("%s: a set_strings was sent: %v", what, m["language"])
				}
			case <-deadline:
				return
			}
		}
	}
	c := dial()

	// English is what the UI starts in: following an instance with no language, or one in English, says nothing
	d.SetLanguageSetting("auto")
	d.SetInstanceLanguage("")
	d.SetInstanceLanguage("en")
	none(c, "English at the start")
	if d.Language() != "en" {
		t.Fatalf("language = %q", d.Language())
	}

	// auto follows the instance: French, then the table for the UI
	d.SetInstanceLanguage("fr")
	m := next(c)
	strs, _ := m["strings"].(map[string]any)
	if m["language"] != "fr" || strs["state.offline"] != "Hors ligne" || strs["todo.count"] != "{n} à faire" {
		t.Fatalf("set_strings = %v (%d strings)", m["language"], len(strs))
	}
	// the LCD's own setting wins over the instance
	d.SetLanguageSetting("en")
	if m := next(c); m["language"] != "en" {
		t.Fatalf("back to English: %v", m["language"])
	}
	d.SetLanguageSetting("en") // repeated: nothing to say
	none(c, "a repeated setting")
	d.SetLanguageSetting("auto")
	if m := next(c); m["language"] != "fr" {
		t.Fatalf("auto again: %v", m["language"])
	}
	// an instance in a language with no table: English
	d.SetInstanceLanguage("de")
	if m := next(c); m["language"] != "en" {
		t.Fatalf("no table for de: %v", m["language"])
	}

	// a UI that starts later is told the language in use, unless that is English
	d.SetInstanceLanguage("fr")
	next(c)
	if m := next(dial()); m["language"] != "fr" {
		t.Fatalf("late client: %v", m["language"])
	}
	d.SetInstanceLanguage("")
	next(c)
	none(dial(), "a late client when the language is English")
}

// UIReady follows the client that said ui_ready: another client (webd's own short connections) does not set it, and it
// ends when that client goes.
func TestUIDaemonUIReadyFollowsTheUIConnection(t *testing.T) {
	sockPath := filepath.Join(t.TempDir(), "test_ui_ready.sock")
	d := New(Options{UnixPath: sockPath})
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go d.Run(ctx)
	time.Sleep(50 * time.Millisecond)

	ready := func() bool { return d.Snapshot()["UIReady"].Value().(bool) }
	waitFor := func(want bool, what string) {
		t.Helper()
		deadline := time.Now().Add(2 * time.Second)
		for ready() != want {
			if time.Now().After(deadline) {
				t.Fatalf("UIReady = %v, want %v %s", !want, want, what)
			}
			time.Sleep(10 * time.Millisecond)
		}
	}

	other, err := net.Dial("unix", sockPath)
	if err != nil {
		t.Fatalf("failed to connect: %v", err)
	}
	defer other.Close()
	ui, err := net.Dial("unix", sockPath)
	if err != nil {
		t.Fatalf("failed to connect: %v", err)
	}
	time.Sleep(50 * time.Millisecond)
	if ready() {
		t.Fatal("UIReady before any client said ui_ready")
	}

	if _, err := ui.Write([]byte(`{"cmd":"ui_ready"}` + "\n")); err != nil {
		t.Fatalf("write failed: %v", err)
	}
	waitFor(true, "after the UI said ui_ready")

	_ = other.Close()
	time.Sleep(50 * time.Millisecond)
	if !ready() {
		t.Fatal("UIReady dropped when another client left")
	}

	_ = ui.Close()
	waitFor(false, "after the UI disconnected")
}

func TestUIDaemonSendsOnlyTheEntitiesThatChanged(t *testing.T) {
	sockPath := filepath.Join(t.TempDir(), "test_ui_entities.sock")
	d := New(Options{UnixPath: sockPath})
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go d.Run(ctx)
	time.Sleep(50 * time.Millisecond)

	dial := func() (net.Conn, func() map[string]any) {
		t.Helper()
		conn, err := net.Dial("unix", sockPath)
		if err != nil {
			t.Fatalf("failed to connect: %v", err)
		}
		time.Sleep(100 * time.Millisecond) // the daemon registers a client after it accepts the connection
		dec := json.NewDecoder(bufio.NewReader(conn))
		return conn, func() map[string]any {
			t.Helper()
			_ = conn.SetReadDeadline(time.Now().Add(2 * time.Second))
			for {
				var m map[string]any
				if err := dec.Decode(&m); err != nil {
					t.Fatalf("no ha_entity_states message: %v", err)
				}
				if m["cmd"] == "ha_entity_states" {
					return m
				}
			}
		}
	}
	conn, next := dial()
	defer conn.Close()

	d.SetEntityStates(`{"light.a":{"state":"on"},"light.b":{"state":"off"},"light.c":{"state":"on"}}`)
	if m := next(); m["partial"] != nil || len(m["entities"].(map[string]any)) != 3 {
		t.Fatalf("the first set is not sent whole: %v", m)
	}
	d.SetEntityStates(`{"light.a":{"state":"on"},"light.b":{"state":"off"},"light.c":{"state":"on"}}`) // no change: nothing sent
	d.SetEntityStates(`{"light.a":{"state":"on"},"light.b":{"state":"on"}}`)
	m := next()
	ents, _ := m["entities"].(map[string]any)
	removed, _ := m["removed"].([]any)
	if m["partial"] != true || len(ents) != 1 || ents["light.b"] == nil || len(removed) != 1 || removed[0] != "light.c" {
		t.Fatalf("delta = %v", m)
	}

	late, nextLate := dial()
	defer late.Close()
	if m := nextLate(); m["partial"] != nil || len(m["entities"].(map[string]any)) != 2 {
		t.Fatalf("a client that connects does not get the full set: %v", m)
	}

	// The UI empties its list when Home Assistant disconnects, so the same states must be sent whole afterwards.
	d.SetHAStatus(true, true)
	d.SetHAStatus(true, false)
	d.SetHAStatus(true, true)
	d.SetEntityStates(`{"light.a":{"state":"on"},"light.b":{"state":"on"}}`)
	if m := next(); m["partial"] != nil || len(m["entities"].(map[string]any)) != 2 {
		t.Fatalf("the full set is not sent after a reconnection: %v", m)
	}
}
