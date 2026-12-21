package webd

import (
	"bytes"
	"context"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func testBase(t *testing.T) *haPictureBase {
	t.Helper()
	var b haPictureBase
	b.set(&net.TCPAddr{IP: net.ParseIP("192.168.0.22"), Port: 51234}, 8123, false)
	return &b
}

func TestPictureResolveOnlyTheHomeAssistantHost(t *testing.T) {
	b := testBase(t)
	cases := map[string]string{
		"/api/image/serve/abc/512x512":                             "http://192.168.0.22:8123/api/image/serve/abc/512x512",
		"/local/alice.png":                                         "http://192.168.0.22:8123/local/alice.png",
		"/api/media_player_proxy/media_player.k?token=ab&cache=12": "http://192.168.0.22:8123/api/media_player_proxy/media_player.k?token=ab&cache=12",
		"http://192.168.0.22:8123/local/a.png":                     "http://192.168.0.22:8123/local/a.png",
		"http://192.168.0.22:9999/other.png":                       "http://192.168.0.22:9999/other.png", // same host, any port
		"http://192.168.0.250:8123/api/image/serve/x/1x1":          "",                                   // another host
		"https://example.com/a.png":                                "",
		"//evil.example/a.png":                                     "",
		"file:///etc/passwd":                                       "",
		"relative.png":                                             "",
		"":                                                         "",
	}
	for in, want := range cases {
		if got := b.resolve(in); got != want {
			t.Errorf("resolve(%q) = %q, want %q", in, got, want)
		}
	}
	var empty haPictureBase
	if got := empty.resolve("/local/a.png"); got != "" {
		t.Errorf("before ha.hello, resolve = %q, want empty", got)
	}
}

func TestScalePictureCropsToSquareAndAverages(t *testing.T) {
	// 300x200: left half red, right half blue. The middle 200x200 square is half red, half blue.
	src := image.NewRGBA(image.Rect(0, 0, 300, 200))
	for y := 0; y < 200; y++ {
		for x := 0; x < 300; x++ {
			if x < 150 {
				src.Set(x, y, color.RGBA{255, 0, 0, 255})
			} else {
				src.Set(x, y, color.RGBA{0, 0, 255, 255})
			}
		}
	}
	var buf bytes.Buffer
	if err := png.Encode(&buf, src); err != nil {
		t.Fatal(err)
	}
	got, err := scalePicture(buf.Bytes(), 96)
	if err != nil {
		t.Fatal(err)
	}
	if got.Bounds().Dx() != 96 || got.Bounds().Dy() != 96 {
		t.Fatalf("size = %v, want 96x96", got.Bounds())
	}
	if c := got.RGBAAt(5, 48); c.R < 250 || c.B > 5 {
		t.Errorf("left pixel = %v, want red", c)
	}
	if c := got.RGBAAt(90, 48); c.B < 250 || c.R > 5 {
		t.Errorf("right pixel = %v, want blue", c)
	}
}

func TestScalePictureFitKeepsTheProportions(t *testing.T) {
	// A 640x360 frame (16:9): red on the left half, blue on the right.
	src := image.NewRGBA(image.Rect(0, 0, 640, 360))
	for y := 0; y < 360; y++ {
		for x := 0; x < 640; x++ {
			if x < 320 {
				src.Set(x, y, color.RGBA{255, 0, 0, 255})
			} else {
				src.Set(x, y, color.RGBA{0, 0, 255, 255})
			}
		}
	}
	var buf bytes.Buffer
	if err := png.Encode(&buf, src); err != nil {
		t.Fatal(err)
	}
	got, err := scalePictureFit(buf.Bytes(), 160)
	if err != nil {
		t.Fatal(err)
	}
	if got.Bounds().Dx() != 160 || got.Bounds().Dy() != 90 {
		t.Fatalf("size = %v, want 160x90 (the frame is not cropped)", got.Bounds())
	}
	if c := got.RGBAAt(2, 45); c.R < 250 || c.B > 5 {
		t.Errorf("left edge = %v, want red (the sides are kept)", c)
	}
	if c := got.RGBAAt(157, 45); c.B < 250 || c.R > 5 {
		t.Errorf("right edge = %v, want blue (the sides are kept)", c)
	}

	// A portrait frame is limited by its height, and a small one is not enlarged.
	tall := image.NewRGBA(image.Rect(0, 0, 90, 320))
	buf.Reset()
	if err := png.Encode(&buf, tall); err != nil {
		t.Fatal(err)
	}
	got, err = scalePictureFit(buf.Bytes(), 160)
	if err != nil {
		t.Fatal(err)
	}
	if got.Bounds().Dx() != 45 || got.Bounds().Dy() != 160 {
		t.Fatalf("portrait size = %v, want 45x160", got.Bounds())
	}
	small := image.NewRGBA(image.Rect(0, 0, 80, 60))
	buf.Reset()
	if err := png.Encode(&buf, small); err != nil {
		t.Fatal(err)
	}
	got, err = scalePictureFit(buf.Bytes(), 160)
	if err != nil {
		t.Fatal(err)
	}
	if got.Bounds().Dx() != 80 || got.Bounds().Dy() != 60 {
		t.Fatalf("small size = %v, want 80x60 (not enlarged)", got.Bounds())
	}
}

func TestCamerasAndImagesAreFitPictures(t *testing.T) {
	for _, id := range []string{"camera.door", "image.map"} {
		if !isPictureEntity(id) || !isFitPicture(id) {
			t.Errorf("%s should be a picture that keeps its proportions", id)
		}
	}
	for _, id := range []string{"person.a", "device_tracker.b", "media_player.c"} {
		if !isPictureEntity(id) || isFitPicture(id) {
			t.Errorf("%s should be a picture cropped to a square", id)
		}
	}
	if isPictureEntity("sensor.x") {
		t.Error("a sensor has no picture")
	}
}

func TestScalePictureFlattensTransparencyOntoTheBackground(t *testing.T) {
	src := image.NewNRGBA(image.Rect(0, 0, 10, 10)) // fully transparent
	var buf bytes.Buffer
	if err := png.Encode(&buf, src); err != nil {
		t.Fatal(err)
	}
	got, err := scalePicture(buf.Bytes(), 4)
	if err != nil {
		t.Fatal(err)
	}
	if c := got.RGBAAt(1, 1); c != pictureBackground {
		t.Errorf("pixel = %v, want the background %v", c, pictureBackground)
	}
}

func TestScalePictureRejectsGarbage(t *testing.T) {
	if _, err := scalePicture([]byte("not an image"), 96); err == nil {
		t.Fatal("expected an error")
	}
}

func TestFetchPictureScalesAndRefusesBadResponses(t *testing.T) {
	src := image.NewRGBA(image.Rect(0, 0, 512, 512))
	for y := 0; y < 512; y++ {
		for x := 0; x < 512; x++ {
			src.Set(x, y, color.RGBA{uint8(x / 2), uint8(y / 2), 128, 255})
		}
	}
	var jpg bytes.Buffer
	if err := jpeg.Encode(&jpg, src, nil); err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/ok", func(w http.ResponseWriter, r *http.Request) { w.Write(jpg.Bytes()) })
	mux.HandleFunc("/missing", func(w http.ResponseWriter, r *http.Request) { http.NotFound(w, r) })
	mux.HandleFunc("/text", func(w http.ResponseWriter, r *http.Request) { w.Write([]byte("hello")) })
	mux.HandleFunc("/away", func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "http://192.0.2.1/a.png", http.StatusFound)
	})
	srv := httptest.NewServer(mux)
	defer srv.Close()

	raw, n, err := fetchPicture(context.Background(), pictureClient(), srv.URL+"/ok")
	if err != nil {
		t.Fatal(err)
	}
	if n != jpg.Len() {
		t.Errorf("source bytes = %d, want %d", n, jpg.Len())
	}
	out, err := jpeg.Decode(bytes.NewReader(raw))
	if err != nil {
		t.Fatal(err)
	}
	if out.Bounds().Dx() != pictureSize || out.Bounds().Dy() != pictureSize {
		t.Errorf("scaled size = %v, want %dx%d", out.Bounds(), pictureSize, pictureSize)
	}
	for _, path := range []string{"/missing", "/text", "/away"} {
		if _, _, err := fetchPicture(context.Background(), pictureClient(), srv.URL+path); err == nil {
			t.Errorf("%s: expected an error", path)
		}
	}
}

func TestWithPicturesLeavesEntitiesWithoutAPictureAlone(t *testing.T) {
	s := &Server{}
	s.picBase = *testBase(t)
	in := map[string]HAEntityInfo{
		"sensor.x":     {EntityID: "sensor.x", Attributes: map[string]any{"entity_picture": "/local/a.png"}},
		"person.alice": {EntityID: "person.alice", Attributes: map[string]any{"gps_accuracy": 5.0}},
	}
	out := s.withPictures(in)
	if len(out) != 2 || len(s.pictures.m) != 0 {
		t.Fatalf("out=%v pictures=%v, want no picture work", out, s.pictures.m)
	}
	if _, ok := out["person.alice"].Attributes[pictureAttr]; ok {
		t.Error("a person without entity_picture must not get a picture")
	}
}

func TestWritePictureFileIsContentAddressedAndReplacesOlderOnes(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "pics")
	one, err := writePictureFile(dir, "person.alice", []byte("first"))
	if err != nil {
		t.Fatal(err)
	}
	if filepath.Dir(one) != dir || !strings.HasPrefix(filepath.Base(one), "person.alice-") {
		t.Fatalf("path = %q", one)
	}
	if b, err := os.ReadFile(one); err != nil || string(b) != "first" {
		t.Fatalf("content = %q, %v", b, err)
	}
	if info, _ := os.Stat(one); info.Mode().Perm() != 0o644 {
		t.Errorf("mode = %v, want 0644", info.Mode().Perm())
	}
	same, _ := writePictureFile(dir, "person.alice", []byte("first"))
	if same != one {
		t.Errorf("the same picture got a new path: %q vs %q", same, one)
	}
	other, err := writePictureFile(dir, "person.bob", []byte("bob"))
	if err != nil {
		t.Fatal(err)
	}
	two, err := writePictureFile(dir, "person.alice", []byte("second"))
	if err != nil {
		t.Fatal(err)
	}
	if two == one {
		t.Fatal("a changed picture must get a new path")
	}
	for _, p := range []string{one} {
		if _, err := os.Stat(p); !os.IsNotExist(err) {
			t.Errorf("%s should be gone", p)
		}
	}
	for _, p := range []string{two, other} {
		if _, err := os.Stat(p); err != nil {
			t.Errorf("%s should exist: %v", p, err)
		}
	}
	if left, _ := filepath.Glob(filepath.Join(dir, ".tmp-*")); len(left) != 0 {
		t.Errorf("temporary files left: %v", left)
	}
}

func TestPictureFileNameIsSafe(t *testing.T) {
	n := pictureFileName("person.../../etc/x y", []byte("a"))
	if strings.ContainsAny(n, "/\\ ") || !strings.HasSuffix(n, ".jpg") {
		t.Errorf("unsafe name %q", n)
	}
}

func TestRedactQueryHidesTheToken(t *testing.T) {
	got := redactQuery("http://192.168.0.22:8123/api/media_player_proxy/media_player.k?token=secret&cache=1")
	if strings.Contains(got, "secret") || !strings.HasPrefix(got, "http://192.168.0.22:8123/api/media_player_proxy/media_player.k") {
		t.Errorf("redactQuery = %q", got)
	}
	if redactQuery("http://x/a.png") != "http://x/a.png" {
		t.Error("a URL without a query must be left alone")
	}
}

// jpegOf is a w x h JPEG with a gradient, as a camera would send it.
func jpegOf(t *testing.T, w, h int) []byte {
	t.Helper()
	src := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			src.Set(x, y, color.RGBA{uint8(x), uint8(y), 128, 255})
		}
	}
	var out bytes.Buffer
	if err := jpeg.Encode(&out, src, nil); err != nil {
		t.Fatal(err)
	}
	return out.Bytes()
}

func TestFitPictureUpToTwiceTheFitSizeIsWrittenAsItCame(t *testing.T) {
	small := jpegOf(t, 640, 360)
	edge := jpegOf(t, picturePassMax, 720)
	big := jpegOf(t, picturePassMax+2, 720)
	var pngBuf bytes.Buffer
	if err := png.Encode(&pngBuf, image.NewRGBA(image.Rect(0, 0, 64, 64))); err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/small", func(w http.ResponseWriter, r *http.Request) { w.Write(small) })
	mux.HandleFunc("/edge", func(w http.ResponseWriter, r *http.Request) { w.Write(edge) })
	mux.HandleFunc("/big", func(w http.ResponseWriter, r *http.Request) { w.Write(big) })
	mux.HandleFunc("/png", func(w http.ResponseWriter, r *http.Request) { w.Write(pngBuf.Bytes()) })
	srv := httptest.NewServer(mux)
	defer srv.Close()
	ctx := context.Background()

	for _, c := range []struct {
		path string
		src  []byte
		w, h int
	}{{"/small", small, 640, 360}, {"/edge", edge, picturePassMax, 720}} {
		got, err := fetchPictureInfo(ctx, pictureClient(), srv.URL+c.path, true)
		if err != nil {
			t.Fatal(err)
		}
		if !got.passed || !bytes.Equal(got.jpg, c.src) {
			t.Errorf("%s: passed=%v, %d B, want the %d B download itself", c.path, got.passed, len(got.jpg), len(c.src))
		}
		if got.srcW != c.w || got.srcH != c.h {
			t.Errorf("%s: source size %dx%d, want %dx%d", c.path, got.srcW, got.srcH, c.w, c.h)
		}
	}

	// Bigger than that: decoded and scaled here, to the fit size.
	got, err := fetchPictureInfo(ctx, pictureClient(), srv.URL+"/big", true)
	if err != nil {
		t.Fatal(err)
	}
	cfg, err := jpeg.DecodeConfig(bytes.NewReader(got.jpg))
	if err != nil {
		t.Fatal(err)
	}
	if got.passed || cfg.Width != pictureFitSize {
		t.Errorf("big: passed=%v width %d, want scaled to %d", got.passed, cfg.Width, pictureFitSize)
	}
	if got.srcW != picturePassMax+2 || got.srcH != 720 {
		t.Errorf("big: source size %dx%d", got.srcW, got.srcH)
	}

	// A PNG may be transparent: it is flattened and written as a JPEG.
	got, err = fetchPictureInfo(ctx, pictureClient(), srv.URL+"/png", true)
	if err != nil {
		t.Fatal(err)
	}
	if got.passed {
		t.Error("png: written as it came")
	}
	if _, err := jpeg.DecodeConfig(bytes.NewReader(got.jpg)); err != nil {
		t.Errorf("png: not written as a JPEG: %v", err)
	}

	// An avatar is still cropped to a square, however small it is.
	got, err = fetchPictureInfo(ctx, pictureClient(), srv.URL+"/small", false)
	if err != nil {
		t.Fatal(err)
	}
	if cfg, _ := jpeg.DecodeConfig(bytes.NewReader(got.jpg)); got.passed || cfg.Width != pictureSize || cfg.Height != pictureSize {
		t.Errorf("avatar: passed=%v %dx%d, want a %d px square", got.passed, cfg.Width, cfg.Height, pictureSize)
	}
}

func TestCameraFetchURLAsksHomeAssistantForTheFitSize(t *testing.T) {
	const base = "http://192.168.1.22:8123/api/camera_proxy/camera.door?token=abc"
	if got := cameraFetchURL(base, 0, 0); got != base {
		t.Errorf("shape not known yet: %s", got)
	}
	for _, c := range []struct {
		w, h         int
		wantW, wantH string
	}{{1920, 1080, "640", "360"}, {1080, 1920, "360", "640"}, {2592, 1944, "640", "480"}} {
		u, err := url.Parse(cameraFetchURL(base, c.w, c.h))
		if err != nil {
			t.Fatal(err)
		}
		q := u.Query()
		if q.Get("token") != "abc" || q.Get("width") != c.wantW || q.Get("height") != c.wantH || u.Path != "/api/camera_proxy/camera.door" {
			t.Errorf("%dx%d: %s", c.w, c.h, u)
		}
	}
	// A camera whose frames are written as they came is not asked to scale: that would be a second JPEG generation.
	for _, c := range [][2]int{{640, 360}, {1280, 720}, {720, 1280}} {
		if got := cameraFetchURL(base, c[0], c[1]); got != base {
			t.Errorf("%dx%d asked to scale: %s", c[0], c[1], got)
		}
	}
	// Only Home Assistant's camera proxy scales: any other picture address is left alone.
	for _, other := range []string{"http://192.168.1.22:8123/api/image_proxy/image.map?token=abc", "http://192.168.1.22:8123/local/a.jpg"} {
		if got := cameraFetchURL(other, 1920, 1080); got != other {
			t.Errorf("%s became %s", other, got)
		}
	}
}
