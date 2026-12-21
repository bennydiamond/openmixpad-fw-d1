package webd

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/draw"
	"image/jpeg"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"

	_ "image/png" // registers the PNG decoder for image.Decode
)

// Pictures of person / device_tracker entities (avatars), media_player entities (album art) and camera / image
// entities (a snapshot, kept in proportion and larger, so the popup can pan and zoom it).
//
// Home Assistant sends only the picture's address (`entity_picture`). The device fetches it from the Home Assistant
// it is associated with, scales it to a small square itself, and writes the result to a file in /tmp (a RAM disk, so
// nothing reaches flash). The entity sent to the LCD UI names that file, so the picture itself never travels through
// D-Bus or the JSON. The file name carries a hash of the content: a changed picture is a new path, which is also
// what makes the UI load it again. Pictures are fetched again after a restart, and whenever the address changes (an
// uploaded picture gets a new address).
const (
	pictureSize         = 160 // pixels, square: the biggest the UI shows it (a 3u card), so it is never stretched
	pictureMaxBytes     = 4 << 20
	pictureMaxPixels    = 5000 * 5000
	pictureFetchTimeout = 8 * time.Second
	pictureRetryAfter   = 5 * time.Minute
	pictureJPEGQuality  = 85
	// pictureAttr is the attribute the UI reads: the path of the scaled JPEG, only on the copy sent to the LCD.
	pictureAttr = "picture_file"
	// pictureDir holds the scaled pictures. The UI only loads files from here.
	pictureDir = "/tmp/mixpad_pictures"
)

// pictureFitSize is the long side of a camera frame or an image: the popup shows it at the screen's full height and lets
// the person pan across it and zoom to 2x, so it keeps enough pixels for that.
const pictureFitSize = 640

// picturePassMax is the longest side of a camera frame, an image or a notification picture that is written exactly as
// it came, without decoding or re-encoding it here. The UI decodes every picture anyway, with libjpeg-turbo (NEON),
// at the size it shows: a JPEG decoder can skip the work for 1/2, 1/4 and 1/8 sizes, so a frame up to twice the fit
// size costs the UI about what a 640 px one does. Decoding (pure Go), scaling and encoding again (pure Go) on the
// device took about half a second of CPU per camera frame. Only a bigger frame, a PNG or a CMYK JPEG still goes
// through the decoder here.
const picturePassMax = 2 * pictureFitSize

// cameraProxyPath is where Home Assistant serves a camera's snapshot. It scales the JPEG itself (with libjpeg-turbo,
// on the Home Assistant host) when asked for a width and a height, so a camera with a big sensor arrives small. That
// is a second JPEG generation (a little quality lost, and a lower-quality original re-encoded can even grow), so it is
// asked only of a camera whose frames are too big to be written as they came (over picturePassMax).
const cameraProxyPath = "/api/camera_proxy/"

// pictureBackground is what transparent pixels are composited onto (the card background).
var pictureBackground = color.RGBA{R: 0x16, G: 0x16, B: 0x16, A: 0xFF}

type pictureEntry struct {
	url       string // the address the entity has now
	loadedURL string // the address path was made from
	path      string // the scaled picture's file; empty until the first fetch succeeds
	failedAt  time.Time
	fetching  bool
	fetchedAt time.Time // when the last fetch started (the camera refresh uses it to keep its pace)
	srcW      int       // the camera's own frame size, from the last fetch Home Assistant did not scale: decides
	srcH      int       // whether the next fetch asks it to scale (see cameraFetchURL)
	loggedAt  time.Time // when a fetch was last logged: a camera is fetched every second and must not fill the log
}

// pictureStore holds the scaled pictures, keyed by entity id.
type pictureStore struct {
	mu  sync.Mutex
	m   map[string]*pictureEntry
	dir string // pictureDir unless a test sets another
}

func (p *pictureStore) directory() string {
	if p.dir != "" {
		return p.dir
	}
	return pictureDir
}

// haPictureBase is where the associated Home Assistant serves pictures from, built from the address its connection
// comes from plus the port and TLS flag it stated in ha.hello. Empty until it has said hello.
type haPictureBase struct {
	mu     sync.Mutex
	scheme string
	host   string // IP or name, without a port
	port   int
}

func (b *haPictureBase) set(remote net.Addr, port int, ssl bool) {
	host, _, err := net.SplitHostPort(remote.String())
	if err != nil || host == "" {
		return
	}
	if port <= 0 || port > 65535 {
		port = 8123
	}
	scheme := "http"
	if ssl {
		scheme = "https"
	}
	b.mu.Lock()
	b.scheme, b.host, b.port = scheme, host, port
	b.mu.Unlock()
}

// resolve turns an entity_picture value into a URL the device may fetch, or "" when it must not. Only the host the
// Home Assistant connection comes from is allowed: a relative path is joined to it, and an absolute URL must name
// it. Anything else (another host, another scheme) is refused, so a message cannot make the device fetch an
// arbitrary address.
func (b *haPictureBase) resolve(raw string) string {
	raw = strings.TrimSpace(raw)
	b.mu.Lock()
	scheme, host, port := b.scheme, b.host, b.port
	b.mu.Unlock()
	if raw == "" || host == "" {
		return ""
	}
	base := &url.URL{Scheme: scheme, Host: net.JoinHostPort(host, fmt.Sprint(port))}
	u, err := url.Parse(raw)
	if err != nil {
		return ""
	}
	if u.Scheme == "" && u.Host == "" {
		if !strings.HasPrefix(raw, "/") || strings.HasPrefix(raw, "//") {
			return ""
		}
		return base.ResolveReference(u).String()
	}
	if (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() != host {
		return ""
	}
	return u.String()
}

// decodePicture decodes a JPEG or PNG (refusing absurd sizes) and flattens it onto the card background, so
// transparent pixels average to it and not to black. With [square] it keeps only the middle square.
func decodePicture(data []byte, square bool) (*image.RGBA, error) {
	cfg, _, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		return nil, err
	}
	if cfg.Width <= 0 || cfg.Height <= 0 || cfg.Width*cfg.Height > pictureMaxPixels {
		return nil, fmt.Errorf("picture of %dx%d is out of range", cfg.Width, cfg.Height)
	}
	src, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return nil, err
	}
	b := src.Bounds()
	w, h, x0, y0 := b.Dx(), b.Dy(), b.Min.X, b.Min.Y
	if square {
		side := min(w, h)
		x0, y0 = b.Min.X+(w-side)/2, b.Min.Y+(h-side)/2
		w, h = side, side
	}
	flat := image.NewRGBA(image.Rect(0, 0, w, h))
	if op, ok := src.(interface{ Opaque() bool }); ok && op.Opaque() {
		draw.Draw(flat, flat.Bounds(), src, image.Point{X: x0, Y: y0}, draw.Src)
	} else {
		draw.Draw(flat, flat.Bounds(), &image.Uniform{C: pictureBackground}, image.Point{}, draw.Src)
		draw.Draw(flat, flat.Bounds(), src, image.Point{X: x0, Y: y0}, draw.Over)
	}
	return flat, nil
}

// averageDown scales flat to dstW x dstH by averaging the source pixels each destination pixel covers.
func averageDown(flat *image.RGBA, dstW, dstH int) *image.RGBA {
	srcW, srcH := flat.Bounds().Dx(), flat.Bounds().Dy()
	dst := image.NewRGBA(image.Rect(0, 0, dstW, dstH))
	for y := 0; y < dstH; y++ {
		sy0, sy1 := y*srcH/dstH, max((y+1)*srcH/dstH, y*srcH/dstH+1)
		for x := 0; x < dstW; x++ {
			sx0, sx1 := x*srcW/dstW, max((x+1)*srcW/dstW, x*srcW/dstW+1)
			var r, g, bl, n uint32
			for sy := sy0; sy < sy1; sy++ {
				row := flat.Pix[sy*flat.Stride:]
				for sx := sx0; sx < sx1; sx++ {
					p := row[sx*4:]
					r += uint32(p[0])
					g += uint32(p[1])
					bl += uint32(p[2])
					n++
				}
			}
			o := dst.PixOffset(x, y)
			dst.Pix[o], dst.Pix[o+1], dst.Pix[o+2], dst.Pix[o+3] = uint8(r/n), uint8(g/n), uint8(bl/n), 0xFF
		}
	}
	return dst
}

// scaleRGBA scales flat to dstW x dstH, using Rockchip RGA hardware via mixpad_drm_view
// when available and within hardware limits, and falling back to CPU averageDown.
func scaleRGBA(flat *image.RGBA, dstW, dstH int) *image.RGBA {
	srcW, srcH := flat.Bounds().Dx(), flat.Bounds().Dy()
	if srcW*srcH > pictureSize*pictureSize &&
		srcW <= 4096 && srcH <= 4096 && dstW <= 4096 && dstH <= 4096 &&
		srcW <= dstW*16 && srcH <= dstH*16 &&
		dstW <= srcW*16 && dstH <= srcH*16 &&
		flat.Stride == srcW*4 {
		if _, err := os.Stat("/oem/mixpad_drm_view"); err == nil {
			ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
			defer cancel()
			cmd := exec.CommandContext(ctx, "/oem/mixpad_drm_view", "scale",
				fmt.Sprint(srcW), fmt.Sprint(srcH), fmt.Sprint(dstW), fmt.Sprint(dstH))
			cmd.Stdin = bytes.NewReader(flat.Pix)
			if out, err := cmd.Output(); err == nil && len(out) == dstW*dstH*4 {
				return &image.RGBA{
					Pix:    out,
					Stride: dstW * 4,
					Rect:   image.Rect(0, 0, dstW, dstH),
				}
			}
		}
	}
	return averageDown(flat, dstW, dstH)
}

// scalePicture decodes a JPEG or PNG, crops the middle square and scales it down to size x size.
func scalePicture(data []byte, size int) (*image.RGBA, error) {
	flat, err := decodePicture(data, true)
	if err != nil {
		return nil, err
	}
	return scaleRGBA(flat, size, size), nil
}

// scalePictureFit decodes a JPEG or PNG and scales it down to fit in maxSide x maxSide, keeping its proportions
// (a camera frame is not cropped). A picture already smaller than that is not enlarged.
func scalePictureFit(data []byte, maxSide int) (*image.RGBA, error) {
	flat, err := decodePicture(data, false)
	if err != nil {
		return nil, err
	}
	w, h := flat.Bounds().Dx(), flat.Bounds().Dy()
	if w <= maxSide && h <= maxSide {
		return flat, nil
	}
	if w >= h {
		return scaleRGBA(flat, maxSide, max(h*maxSide/w, 1)), nil
	}
	return scaleRGBA(flat, max(w*maxSide/h, 1), maxSide), nil
}

// fetchPicture downloads rawURL (never leaving its host) and returns the picture scaled to a square, as a JPEG.
func fetchPicture(ctx context.Context, client *http.Client, rawURL string) (jpg []byte, srcBytes int, err error) {
	return fetchPictureAs(ctx, client, rawURL, false)
}

// fetchPictureAs is fetchPicture, keeping the picture's proportions when [fit] is set (a camera frame) and cropping
// it to a square otherwise (an avatar, album art).
func fetchPictureAs(ctx context.Context, client *http.Client, rawURL string, fit bool) (jpg []byte, srcBytes int, err error) {
	got, err := fetchPictureInfo(ctx, client, rawURL, fit)
	return got.jpg, got.srcBytes, err
}

// fetchedPicture is a fetched picture: the JPEG to write, the size of the download and of the picture it came from,
// and whether the JPEG is the download itself (nothing decoded or encoded here).
type fetchedPicture struct {
	jpg        []byte
	srcBytes   int
	srcW, srcH int
	passed     bool
}

// fetchPictureInfo is fetchPictureAs, saying more about what it did.
func fetchPictureInfo(ctx context.Context, client *http.Client, rawURL string, fit bool) (fetchedPicture, error) {
	var got fetchedPicture
	ctx, cancel := context.WithTimeout(ctx, pictureFetchTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		return got, err
	}
	resp, err := client.Do(req)
	if err != nil {
		return got, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return got, fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	var buf bytes.Buffer
	if _, err := buf.ReadFrom(io.LimitReader(resp.Body, pictureMaxBytes+1)); err != nil {
		return got, err
	}
	if buf.Len() > pictureMaxBytes {
		return got, errors.New("picture is larger than 4 MiB")
	}
	got.srcBytes = buf.Len()
	if cfg, _, err := image.DecodeConfig(bytes.NewReader(buf.Bytes())); err == nil {
		got.srcW, got.srcH = cfg.Width, cfg.Height
	}
	if fit && passesAsIs(buf.Bytes()) {
		got.jpg, got.passed = buf.Bytes(), true
		return got, nil
	}
	var img *image.RGBA
	if fit {
		img, err = scalePictureFit(buf.Bytes(), pictureFitSize)
	} else {
		img, err = scalePicture(buf.Bytes(), pictureSize)
	}
	if err != nil {
		return got, err
	}
	var out bytes.Buffer
	if err := jpeg.Encode(&out, img, &jpeg.Options{Quality: pictureJPEGQuality}); err != nil {
		return got, err
	}
	got.jpg = out.Bytes()
	return got, nil
}

// passesAsIs is true for a picture that can be written exactly as it came: a JPEG (no transparency to flatten) that
// is not CMYK and whose longest side is at most picturePassMax. Only its header is read.
func passesAsIs(data []byte) bool {
	cfg, format, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || format != "jpeg" || cfg.ColorModel == color.CMYKModel {
		return false
	}
	return cfg.Width > 0 && cfg.Height > 0 && max(cfg.Width, cfg.Height) <= picturePassMax
}

// cameraFetchURL is the address a camera's snapshot is fetched from. A camera whose own frames (srcW x srcH, unknown
// before the first fetch) are bigger than picturePassMax is asked, through Home Assistant's camera proxy, for the frame
// scaled to fit pictureFitSize in the same shape: Home Assistant only scales down, by a factor of n/8 that keeps both
// sides at least the size asked for. Any other camera, and any other address, is fetched as it is.
func cameraFetchURL(raw string, srcW, srcH int) string {
	if srcW <= 0 || srcH <= 0 || max(srcW, srcH) <= picturePassMax {
		return raw
	}
	u, err := url.Parse(raw)
	if err != nil || !strings.HasPrefix(u.Path, cameraProxyPath) {
		return raw
	}
	w, h := pictureFitSize, max(srcH*pictureFitSize/srcW, 1)
	if srcH > srcW {
		w, h = max(srcW*pictureFitSize/srcH, 1), pictureFitSize
	}
	q := u.Query()
	q.Set("width", fmt.Sprint(w))
	q.Set("height", fmt.Sprint(h))
	u.RawQuery = q.Encode()
	return u.String()
}

// pictureClient never follows a redirect to another host.
func pictureClient() *http.Client {
	return &http.Client{
		Timeout: pictureFetchTimeout,
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			if len(via) >= 3 {
				return errors.New("too many redirects")
			}
			if req.URL.Host != via[0].URL.Host {
				return errors.New("redirect to another host")
			}
			return nil
		},
	}
}

func isPictureEntity(id string) bool {
	return strings.HasPrefix(id, "person.") || strings.HasPrefix(id, "device_tracker.") ||
		strings.HasPrefix(id, "media_player.") || isFitPicture(id)
}

// isFitPicture is true for the pictures that keep their proportions (a camera frame or an image) instead of being
// cropped to a square.
func isFitPicture(id string) bool {
	return strings.HasPrefix(id, "camera.") || strings.HasPrefix(id, "image.")
}

// withPictures returns the entities with each scaled picture attached, starting a fetch for any picture the device
// does not have yet (the UI gets another push when it arrives). Entities without a picture are returned as they are.
// Pictures of entities not in the map are forgotten.
func (s *Server) withPictures(in map[string]HAEntityInfo) map[string]HAEntityInfo {
	s.pictures.mu.Lock()
	defer s.pictures.mu.Unlock()
	if s.pictures.m == nil {
		s.pictures.m = make(map[string]*pictureEntry)
		// Files left by an earlier run belong to nobody now.
		removePictureFiles(s.pictures.directory(), func(string) bool { return true })
	}
	for id, ent := range s.pictures.m {
		if _, ok := in[id]; !ok {
			s.dropPicture(id, ent)
		}
	}
	out := make(map[string]HAEntityInfo, len(in))
	for id, e := range in {
		out[id] = e
		if !isPictureEntity(id) {
			continue
		}
		raw, _ := e.Attributes["entity_picture"].(string)
		u := s.picBase.resolve(raw)
		if u == "" {
			if ent := s.pictures.m[id]; ent != nil {
				s.dropPicture(id, ent)
			}
			continue
		}
		ent := s.pictures.m[id]
		if ent == nil || ent.url != u {
			ent = &pictureEntry{url: u, loadedURL: loadedOf(ent), path: pathOf(ent)}
			if prev := s.pictures.m[id]; prev != nil {
				// A camera's address changes with every new access token (about every 5 minutes): its shape does not.
				ent.srcW, ent.srcH = prev.srcW, prev.srcH
			}
			s.pictures.m[id] = ent
		}
		if ent.loadedURL != u && !ent.fetching && (ent.failedAt.IsZero() || time.Since(ent.failedAt) > pictureRetryAfter) {
			ent.fetching = true
			go s.loadPicture(id, u)
		}
		if ent.path != "" {
			attrs := make(map[string]any, len(e.Attributes)+1)
			for k, v := range e.Attributes {
				attrs[k] = v
			}
			attrs[pictureAttr] = ent.path
			e.Attributes = attrs
			out[id] = e
		}
	}
	return out
}

// pathOf and loadedOf keep the previous picture on show while a changed address is being fetched.
func pathOf(e *pictureEntry) string {
	if e == nil {
		return ""
	}
	return e.path
}

func loadedOf(e *pictureEntry) string {
	if e == nil {
		return ""
	}
	return e.loadedURL
}

// dropPicture forgets an entity's picture and deletes its file. The caller holds s.pictures.mu.
func (s *Server) dropPicture(id string, ent *pictureEntry) {
	delete(s.pictures.m, id)
	if ent.path != "" {
		os.Remove(ent.path)
	}
}

func (s *Server) loadPicture(id, u string) {
	start := time.Now()
	fetchURL := u
	if isCameraEntity(id) {
		s.pictures.mu.Lock()
		if ent := s.pictures.m[id]; ent != nil {
			fetchURL = cameraFetchURL(u, ent.srcW, ent.srcH)
		}
		s.pictures.mu.Unlock()
	}
	got, err := fetchPictureInfo(context.Background(), pictureClient(), fetchURL, isFitPicture(id))
	var path string
	if err == nil {
		path, err = writePictureFile(s.pictures.directory(), id, got.jpg)
	}
	took := time.Since(start)

	s.pictures.mu.Lock()
	ent := s.pictures.m[id]
	stale := ent == nil || ent.url != u
	changed := false
	if !stale {
		ent.fetching = false
		// Only an unscaled frame tells the camera's own size: a scaled one would make the next fetch unscaled again.
		if fetchURL == u && got.srcW > 0 && got.srcH > 0 {
			ent.srcW, ent.srcH = got.srcW, got.srcH
		}
		if err != nil {
			ent.failedAt = time.Now()
		} else {
			changed = ent.path != path
			ent.path, ent.loadedURL = path, u
			ent.failedAt = time.Time{}
		}
	}
	logIt := !stale && (err != nil || time.Since(ent.loggedAt) > time.Minute)
	if logIt {
		ent.loggedAt = time.Now()
	}
	s.pictures.mu.Unlock()

	if err != nil {
		if logIt {
			s.o.Log.Printf("warn: picture of %s from %s: %v", id, redactQuery(fetchURL), err)
		}
	} else if logIt {
		how := "scaled"
		if got.passed {
			how = "kept as it came"
		}
		s.o.Log.Printf("info: picture of %s: %d B (%dx%d) fetched, %s (%d B JPEG) and written to %s in %v", id,
			got.srcBytes, got.srcW, got.srcH, how, len(got.jpg), path, took)
	}
	// A snapshot identical to the one on show has the same file name: the UI has nothing new to load.
	if changed {
		s.forwardSubscribedEntitiesToUI()
	}
}

// pictureFileName is a safe file name for an entity's picture: the entity id (letters, digits, `_`, `.`, `-` only)
// and the first bytes of a hash of the content.
func pictureFileName(entityID string, jpg []byte) string {
	clean := strings.Map(func(r rune) rune {
		switch {
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9', r == '_', r == '-', r == '.':
			return r
		}
		return '_'
	}, entityID)
	sum := sha256.Sum256(jpg)
	return clean + "-" + hex.EncodeToString(sum[:6]) + ".jpg"
}

// writePictureFile stores jpg in dir (created if needed) under its content-addressed name, replacing a file
// atomically, and removes the entity's older pictures. It returns the path.
func writePictureFile(dir, entityID string, jpg []byte) (string, error) {
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return "", err
	}
	name := pictureFileName(entityID, jpg)
	final := filepath.Join(dir, name)
	tmp, err := os.CreateTemp(dir, ".tmp-*")
	if err != nil {
		return "", err
	}
	_, werr := tmp.Write(jpg)
	cerr := tmp.Close()
	if werr != nil || cerr != nil {
		os.Remove(tmp.Name())
		return "", errors.Join(werr, cerr)
	}
	if err := os.Chmod(tmp.Name(), 0o644); err != nil {
		os.Remove(tmp.Name())
		return "", err
	}
	if err := os.Rename(tmp.Name(), final); err != nil {
		os.Remove(tmp.Name())
		return "", err
	}
	prefix := strings.TrimSuffix(name, name[strings.LastIndex(name, "-"):]) + "-"
	removePictureFiles(dir, func(n string) bool { return strings.HasPrefix(n, prefix) && n != name })
	return final, nil
}

// removePictureFiles deletes the files in dir whose name satisfies match (and stale temporary files).
func removePictureFiles(dir string, match func(name string) bool) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	for _, e := range entries {
		if strings.HasPrefix(e.Name(), ".tmp-") || match(e.Name()) {
			os.Remove(filepath.Join(dir, e.Name()))
		}
	}
}

// redactQuery drops the query string of a URL before it is logged: a media player's picture address carries an
// access token there.
func redactQuery(raw string) string {
	if i := strings.IndexByte(raw, '?'); i >= 0 {
		return raw[:i] + "?..."
	}
	return raw
}

// fetchNotifyPicture resolves rawImage against the associated Home Assistant host, scales it to fit,
// and writes a temporary JPEG under s.pictures.directory() (returning "" on failure).
func (s *Server) fetchNotifyPicture(ctx context.Context, rawImage string) string {
	u := s.picBase.resolve(rawImage)
	if u == "" {
		return ""
	}
	jpg, _, err := fetchPictureAs(ctx, pictureClient(), u, true)
	if err != nil || len(jpg) == 0 {
		return ""
	}
	dir := s.pictures.directory()
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return ""
	}
	sum := sha256.Sum256(jpg)
	final := filepath.Join(dir, fmt.Sprintf("notify-%x.jpg", sum[:6]))
	tmp, err := os.CreateTemp(dir, ".tmp-notify-*.jpg")
	if err != nil {
		return ""
	}
	_, werr := tmp.Write(jpg)
	cerr := tmp.Close()
	if werr != nil || cerr != nil {
		os.Remove(tmp.Name())
		return ""
	}
	if err := os.Chmod(tmp.Name(), 0o644); err != nil {
		os.Remove(tmp.Name())
		return ""
	}
	if err := os.Rename(tmp.Name(), final); err != nil {
		os.Remove(tmp.Name())
		return ""
	}
	return final
}
