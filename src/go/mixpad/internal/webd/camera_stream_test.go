package webd

import (
	"net"
	"strings"
	"testing"
)

func cameraStreamServer(t *testing.T) *Server {
	t.Helper()
	s := newTestServer(t, Options{})
	s.picBase.set(&net.TCPAddr{IP: net.ParseIP("192.168.0.22"), Port: 51234}, 8123, false)
	s.haEntities = map[string]HAEntityInfo{
		"camera.door": {EntityID: "camera.door", Name: "Front door"},
		"sensor.temp": {EntityID: "sensor.temp", Name: "Temp"},
	}
	return s
}

func TestPlayCameraStreamStartsTheVideoPlayerOnTheHomeAssistantHost(t *testing.T) {
	s := cameraStreamServer(t)
	res, err := s.playCameraStream("camera.door", "/api/hls/abc123/master_playlist.m3u8", "")
	if err != nil {
		t.Fatal(err)
	}
	if m, _ := res.(map[string]any); m["played"] != true {
		t.Errorf("result = %v, want played", res)
	}
	st := s.media.State()
	if st.MediaContentID != "http://127.0.0.1:8080/api/hls/abc123/master_playlist.m3u8" {
		t.Errorf("playing %q, want the stream through the local proxy", st.MediaContentID)
	}
	if st.MediaTitle != "Front door" {
		t.Errorf("title = %q, want the camera's name", st.MediaTitle)
	}
	if !strings.Contains(st.MediaContentType, "mpegurl") {
		t.Errorf("content type = %q, want HLS", st.MediaContentType)
	}
}

func TestPlayCameraStreamRefusesWhatIsNotAKnownCameraOrAForeignAddress(t *testing.T) {
	s := cameraStreamServer(t)
	for _, tc := range []struct{ id, url string }{
		{"camera.unknown", "/api/hls/x/master_playlist.m3u8"}, // not in the allowlist
		{"sensor.temp", "/api/hls/x/master_playlist.m3u8"},    // not a camera
		{"", "/api/hls/x/master_playlist.m3u8"},
		{"camera.door", "http://evil.example/stream.m3u8"}, // another host
		{"camera.door", "//evil.example/stream.m3u8"},
		{"camera.door", ""},
		{"camera.door", "/local/video.mp4"}, // on the host, but not an HLS stream
	} {
		if _, err := s.playCameraStream(tc.id, tc.url, ""); err == nil {
			t.Errorf("%q %q: expected an error", tc.id, tc.url)
		}
	}
	if st := s.media.State(); st.MediaContentID != "" {
		t.Errorf("something was played anyway: %q", st.MediaContentID)
	}
}

func TestPlayCameraStreamWithAFailureJustSaysNothingPlayed(t *testing.T) {
	s := cameraStreamServer(t)
	res, err := s.playCameraStream("camera.door", "", "does not support streams")
	if err != nil {
		t.Fatal(err)
	}
	if m, _ := res.(map[string]any); m["played"] != false {
		t.Errorf("result = %v, want not played", res)
	}
	if st := s.media.State(); st.MediaContentID != "" {
		t.Errorf("something was played: %q", st.MediaContentID)
	}
}

func TestRequestCameraStreamIgnoresWhatIsNotAKnownCamera(t *testing.T) {
	s := cameraStreamServer(t)
	// No Home Assistant is connected, and these are not cameras the device knows: nothing must happen or panic.
	for _, id := range []string{"", "sensor.temp", "camera.unknown", "camera.door"} {
		s.requestCameraStream(id)
	}
}
