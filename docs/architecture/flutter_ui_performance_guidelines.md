# Flutter UI Performance & Embedded Graphics Guidelines
**Target Hardware:** Orvibo MixPad D1 (Rockchip RK3326 / Quad Cortex-A35, Mali-G31 GPU, 170x320 Display, Linux DRM/KMS)

---

## 1. Golden Rules for 60/30 FPS on Embedded SoCs

Embedded Linux devices (especially in-wall IoT panels without active cooling) operate under strict constraints:
* **Memory Bandwidth Bottleneck:** The CPU and Mali GPU share a unified DDR3 bus. High-bandwidth operations (offscreen buffers, stencil passes, blur convolutions) starve both the CPU and display scanout.
* **VSync Synchronization:** The display subsystem runs at ~30–60 Hz VSync. A frame that takes even 1 millisecond longer than the VSync deadline misses the flip and drops the framerate in half (e.g., from 30 FPS down to 15–20 FPS).
* **Thermal Envelope:** The device sits inside an enclosed electrical wall junction box. Intensive rendering spikes SoC thermals, triggering kernel thermal throttling.

---

## 2. Heavy Effects to AVOID or RESTRICT

### 🚨 Critical Performance Killers (NEVER use on moving/touch widgets)

#### 1. Gaussian Blur & MaskFilter (`MaskFilter.blur`, `BackdropFilter`, `ImageFilter.blur`)
* **Why it kills performance:**  
  The embedded Mali GPU driver lacks hardware-accelerated Gaussian blur shaders. When `MaskFilter.blur` or `BackdropFilter` is invoked, Skia falls back to **CPU-side 2D convolution filtering** or multi-pass offscreen frame readbacks.
* **Impact:** A single dynamic blur can add **15–35 ms** of raster latency per frame, causing immediate frame drops into the low teens.
* **Rule:**  
  * **Moving/Dragging Widgets (Sliders, Knobs, Scrollers):** **NEVER use blur.** Use layered sharp shadow geometry with decreasing opacity instead (e.g. an offset `RRect` at `0x38000000` and `0x44000000`).  
  * **Static Widgets:** Only acceptable if the widget is stationary and wrapped in `RepaintBoundary` so it is rasterized once and cached.

#### 2. `canvas.clipRRect()` & `canvas.clipPath()` during `paint()`
* **Why it kills performance:**  
  Rounded-rect and path clipping forces the GPU to allocate and write to a Stencil buffer (or create an offscreen clip layer with `saveLayer`), execute stencil test comparisons, and clear the buffer.
* **Rule:**  
  Avoid clipping inside custom painters that update on touch. Instead of clipping an oversized rectangle, calculate and draw the shape directly using `RRect.fromRectAndCorners(...)` with matching corner radii. Zero stencil passes, zero offscreen layers.

#### 3. `Opacity` Widget (vs. Color Alpha)
* **Why it kills performance:**  
  The `Opacity(opacity: 0.5, child: ...)` widget in Flutter calls `saveLayer()`. This allocates a separate offscreen texture the size of the child, draws into it, and composites it back with an alpha multiplier.
* **Rule:**  
  Never wrap moving or frequently updated widgets in `Opacity`. Instead, apply opacity directly to the paint or text style:
  ```dart
  // ❌ SLOW (forces offscreen saveLayer):
  Opacity(opacity: 0.5, child: Container(color: Colors.amber))

  // ✅ FAST (direct GPU single-pass blending):
  Container(color: const Color(0xFFFF9500).withOpacity(0.5))
  ```

#### 4. `BoxShadow` with High `blurRadius` on Frequently Rebuilding Widgets
* **Why it kills performance:**  
  `BoxShadow(blurRadius: 8, ...)` internally generates a blurred mask. If the widget rebuilds or moves every frame (such as following finger dragging), that mask is recalculated continuously.
* **Rule:**  
  Keep `blurRadius` at `0` (hard drop shadow) for dynamic widgets, or use a pre-rendered 9-patch PNG image. Reserve blurred box shadows strictly for static cards that do not change position and are cached with `RepaintBoundary`.

#### 5. Complex Multi-Stop Gradients Created in `paint()`
* **Why it kills performance:**  
  Creating `RadialGradient` or multi-stop `SweepGradient` shaders inside `paint()` on every micro-movement causes Skia shader recreation and heavy fragment shader mathematics on low-tier Mali cores.
* **Rule:**  
  Prefer simple 2-stop `LinearGradient` shaders. Where possible, cache the `Shader` or `Paint` object if the geometry bounds do not change.

#### 6. Oversized Image Assets & Dynamic Downscaling
* **Why it kills performance:**  
  Decoding and downscaling large images (e.g. 1080p images down to 170x320) consumes CPU cycles and Mali texture cache memory.
* **Rule:**  
  All bitmap assets must be pre-scaled to their exact physical display dimensions (170x320 or smaller) before bundling.

#### 7. `ShaderMask` and `ColorFilter` / Complex Blend Modes
* **Why it kills performance:**  
  `ShaderMask` internally forces an offscreen `saveLayer()` pass, renders the widget tree into an offscreen texture, applies the shader, and composites it back. Advanced blend modes (`BlendMode.overlay`, `BlendMode.hardLight`, `BlendMode.colorDodge`) force read-modify-write memory roundtrips that Mali-400 struggles with.
* **Rule:**  
  Never use `ShaderMask` on dynamic or touch-interactive elements. Stick to standard `BlendMode.srcOver` or direct color tinting.

#### 8. Runtime SVG Tessellation (`flutter_svg` with complex vectors)
* **Why it kills performance:**  
  `flutter_svg` parses SVG XML and tessellates vector curves into triangles on the CPU. Complex SVGs redrawn or scaled dynamically spike the CPU to 100%.
* **Rule:**  
  Use Flutter icon fonts (`Icon(Icons.lightbulb)`) or pre-rasterized WebP/PNG assets instead of complex dynamic SVGs.

#### 9. Arbitrary Curved Path Clipping (`ClipPath`)
* **Why it kills performance:**  
  Clipping widgets to arbitrary Bezier curves requires CPU-side path tessellation or multi-pass stencil buffer testing on the Mali GPU.
* **Rule:**  
  Stick to rectangular or simple rounded-corner shapes (`RRect`). Never animate or dynamically deform `ClipPath` geometry during user interaction.

#### 10. Indefinite Tickers & Animations (Pulsing, Breathing, Glowing)
* **Why it kills performance:**  
  Leaving an animation ticker running (e.g. a subtle pulsing glow, breathing indicator, or marquee text) forces Flutter to wake up, re-render, and flip the display 30–60 times per second even when the panel is idle. This consumes 15–30% constant CPU, heats up the enclosed SoC, and starves user touch responsiveness.
* **Rule:**  
  Stop all animation tickers when idle or when the screen turns off. Only run animations during explicit state transitions (e.g. 200ms page slide).

---

## 3. Allowed Usage: Static & Slow-Changing Widgets

If a visual effect (blur, gradient, soft shadow) is necessary for design aesthetic, follow these strict constraints:
1. **Never use on touch-reactive widgets:** Do not put soft shadows, blurs, or `saveLayer` masks on sliders, drag handles, scrolling lists, or animated buttons.
2. **Slow-Changing / Static Widgets Only:** Only use them on static dialogs, modal backdrops, or clock faces that update at most once per minute.
3. **Isolate with `RepaintBoundary`:** Always wrap the static effect in a `RepaintBoundary`. This tells Skia to rasterize the effect into a GPU texture once and reuse it across frames without ever re-running the CPU/GPU filter passes:
   ```dart
   // ✅ SAFE for static widget: rasterized once, never recalculated
   RepaintBoundary(
     child: Container(
       decoration: BoxDecoration(
         boxShadow: [
           BoxShadow(color: Colors.black45, blurRadius: 10.0),
         ],
       ),
       child: const StaticInfoCard(),
     ),
   )
   ```

---

## 4. Flutter State Architecture for Embedded 60 FPS

### 1. Zero Root `setState()` During Dragging
* Never call `setState()` on a parent screen or `PageView` controller from touch callbacks (`onChanged`, pointer listeners).
* Use **`ValueNotifier<T>`** and **`ValueListenableBuilder<T>`**:
  ```dart
  // Inside slider onChanged:
  _brightnessNotifier.value = newPosition; // Only repaints the knob/text!
  // NO setState()!
  ```

### 2. Active-Touch IPC Echo Suppression
* When the UI sends a throttled update to a background daemon (e.g., `HardwareService.setBrightness()`), the daemon will broadcast a state change back over D-Bus/sockets.
* **Guard:** The UI must ignore all incoming state echoes for at least 1.5–2.0 seconds while the user is actively touching or dragging. Never allow an incoming IPC message to call `setState()` while a gesture is in flight.

### 3. `RepaintBoundary` Does Not Make a Blur Free on This Device
* Measured on the D1 (2026-11-09): the power button's `BoxShadow(blurRadius: 8)` cost ~6 GPU render passes and ~8 ms of raster-thread CPU on **every** frame of a slider drag, versus 1 pass / ~3 ms without it.
* Wrapping the button in `RepaintBoundary`, and additionally flagging it `CustomPaint(isComplex: true)`, changed nothing: the stock engine's raster cache did not pick the layer up.
* **What works:** blur once into a `ui.Image` (`PictureRecorder` → `Picture.toImage`) at startup and draw it with `canvas.drawImageRect` (see `_PowerButtonGlowPainter` in `lib/main.dart`). Same pixels, zero per-frame blur.
* Still give fast-changing text (e.g. the live `NN%`) its own `RepaintBoundary` so it does not drag neighbours into its repaint.

### 4. Use `RepaintBoundary`
* Wrap independent, rapidly changing widgets (like sliders or clocks) in `RepaintBoundary`. This prevents repaints from propagating to sibling tiles or background widgets.
