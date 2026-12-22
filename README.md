# A7iii

Minimal macOS app: shows the Sony A7 III live view over USB and can trigger the shutter.
Uses Apple's ImageCaptureCore to send Sony's PTP 2 commands (see `research/`), so it has no dependencies.

## Run
1. On the camera: Menu → Network → **PC Remote Function** → on, and Setup → **USB Connection** → **PC Remote**.
2. Connect USB and turn the camera on.
3. `./build.sh && open build/A7iii.app`

If the camera saves to the PC (Still Img. Save Dest. = PC only, or PC + camera), captured photos go to `~/Pictures/A7iii/`.

## Layout
- `App/SonyCamera.swift`: finds the camera, runs the Sony auth handshake, polls properties, fetches live view, shoots
- `App/PropInfo.swift`: parser for `SDIO_GetAllExtDevicePropInfo` (0x9209)
- `App/main.swift`: window, live view and "Take Photo" (Space)
- `App/Tests/main.swift`: parser self-check, run by `build.sh`

## iOS app
`iOS/A7iii.xcodeproj`: opens on a menu; nothing connects to the camera until you pick a screen, and leaving it disconnects.
- **Live View** (`iOS/A7iiiApp.swift`): looks for the camera on USB or on the camera's Wi-Fi (PTP-IP to 192.168.122.1:15740)
  and shows live view with the camera's settings at the bottom. On iPad (`iOS/LivePreviewView.swift`) it also shows a histogram, the exposure meter and
  every setting the camera reports, read-only. Sony's protocol has no level gauge or focal length, so those can't be shown; Picture Profile shows "--"
  unless the camera reports it (Sony doesn't list it for the A7 III). Needs USB Connection = PC Remote; it says so if the camera is in Mass Storage or MTP.
- **Camera Remote** (`iOS/CameraRemoteView.swift`): iPad only, same connection as Live View; the controls appear once the camera is connected. Changes shutter, aperture, ISO, exposure compensation,
  white balance and focus mode, sets the focus point and takes photos. The choices are the lists the camera reports, so they follow the lens and mode.
  Tapping the focus point only works if the camera lists AF Area Position (0xD2DC); shots left and the M-mode meter show "--" if it doesn't report them.
- **Import Photos** (`iOS/ImportView.swift`): USB only. Lists the photos on each memory card (pick the card at the top), select and import to Photos.
  Needs USB Connection = Mass Storage or MTP; it says so if the camera is in PC Remote.
It shares `App/SonyCamera.swift`, `App/PTPIP.swift` and `App/PropInfo.swift` with the Mac app (which detects the same way). Needs iOS 17+ and Xcode.

1. Open `iOS/A7iii.xcodeproj` in Xcode, select the A7iii target → Signing & Capabilities → pick your Team
   (change the bundle ID if Xcode says it is taken).
2. Connect the camera first: USB (USB-C cable, or Lightning to USB Camera Adapter; USB Connection = PC Remote),
   or Wi-Fi (camera PC Remote over Wi-Fi Direct, then join its network in Settings → Wi-Fi).
3. Run on your iPhone or iPad. Allow camera and local network access when asked; the first Wi-Fi connection must be approved on the camera.

Photos the camera sends to the device are saved to the Photos app (allow access when asked; if refused, they stay inside the app). "Open Photos" jumps to the Photos app.
