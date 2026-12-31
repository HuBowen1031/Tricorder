# Tricorder 0.8

**Disclaimer** — Tricorder is an independent project inspired by *Star Trek*. It is not affiliated with, sponsored by, or endorsed by CBS.

Native SwiftUI instruments for iPhone and iPad running iOS 17 or later. Open Tricorder.xcodeproj in Xcode 16 or later, select your signing team and physical iPhone, and press Command-R. The macOS build uses generated data marked DEMO. No package dependencies are required.

| Tab | Readout | History |
| --- | --- | --- |
| MAG | Calibrated magnetic field in µT | Magnitude or individual X, Y, Z components |
| ACCEL | Acceleration including gravity in g | Magnitude or individual X, Y, Z components |
| GYRO | Angular speed in degrees per second | Magnitude or signed X, Y, Z rates |
| LEVEL | Tilt from the screen facing upward | Tilt, pitch or roll in degrees |
| AIR | Local pressure in hPa and relative height in metres | Pressure or height |
| LIDAR | Target range or two-point span in metres | Depth map or interactive 3D point cloud |

Tap TR-01 for the current instrument's instructions. The chart covers up to 12 seconds of active scanning for motion and 60 seconds for Air. Motion requests 15 samples per second. The barometer uses the system delivery rate. Graphs use sample timestamps.

Pause freezes the graph. Resume excludes movement during the pause from the height change. Reset and switching tabs both start a new trace and establish a new height reference. The app stops sampling when inactive. Readings stay in memory.

Air may request Motion & Fitness permission. If access is unavailable, check Settings → Privacy & Security → Motion & Fitness. If a sensor fails, demo mode is optional and explicitly labeled. Switch tabs or tap TR-01 to return to live measurements on iPhone.

## LiDAR depth scanner

Select LIDAR on a device with rear LiDAR and grant camera access. Aim at a solid object, then a farther wall. Verify that the colours and range change before measuring.

**Test directly on the iPhone with Device Hub screen sharing stopped.** During testing on an iPhone 17 Pro, mirroring coincided with a blank map or a nearly uniform reading of about 0.36 m, even when aiming across the room. The signal label did not catch this. Stopping sharing and tapping Resume restored changing readings. Discard measurements taken while the map is stuck. If necessary, leave LIDAR and reopen it with the rear sensor unobstructed.

* In LIVE, tap a surface to move the crosshair. Center returns it to the middle. The number is the estimated distance from the camera to that point.
* Tap Freeze to stop the camera and hold one depth map in memory. Tap two points to measure their straight-line 3D separation. A third tap starts a new pair. Clear removes the marks. Resume starts a fresh scan.
* Warm colours show nearby surfaces. The colour scale uses depth from the camera plane and saturates at 5 m. A target off to the side can have a longer range than its colour suggests.
* The scanner uses filtered AVFoundation depth. Filtering can fill gaps, especially near edges. Dim frames indicate lower camera quality. Signal strength also accounts for the number of consistent nearby samples. It cannot guarantee accuracy. Dark gaps and “No return” indicate insufficient data. Edges, glass and reflective materials can produce misleading results. Use the numbers as estimates.

The app processes depth on the phone. It does not record camera photos or video, or upload scans. You can save a rendered depth view to Photos with the shutter. Switching tabs discards the scan. On macOS, the map is a static generated example marked DEMO.

### Exploring a scan in 3D

Tap anywhere on the purple **3D** bar at the left of LIDAR. This freezes the current frame and stops the camera. The view opens at the LiDAR camera. Drag to orbit the cloud, pinch to zoom (0.35× to 8×), or tap **Reset View** to return to the camera. The colour of each dot represents its original camera depth. The XYZ guide shows the camera axes. The grid does not identify a physical floor.

Tap **Resume** in 3D to stream fresh point clouds at the same angle and zoom. Each frame replaces the previous one. **Freeze** holds the latest cloud and stops the camera. The purple **2D** bar returns to the map and keeps the scan live or frozen. On a frozen map, select two points and tap **3D** again to see the same A–B measurement in space. Resuming clears the measurement.

The cloud contains one point per usable depth pixel. A 320 × 240 frame can supply 76,800 points. A single view only captures surfaces facing the camera. Rotating it can reveal gaps where other objects blocked the sensor.

### Camera Control

On an iPhone with rear LiDAR and Camera Control running iOS 18 or later, open LIDAR and wait for LIVE. A light press shows the current control. Lightly press twice to choose a control, slide to select it and lightly press to confirm. iOS handles these gestures.

* **View** switches between the live 2D map and the live 3D cloud. The purple 3D bar still opens a held frame.
* **3D Zoom** adjusts the point cloud from 0.35× to 8×. Pinching and Reset View update the same setting.
* **Full click** saves one image of the current plot to Photos, including its markers and orientation. The app asks for add-only access on the first save. The volume buttons can also trigger the system shutter while a valid scan is live. Wait for **SAVED** to confirm the write.

Freeze stops the camera and its hardware controls. Tap Resume to use them again.

## Airport altitude estimate

On a physical iPhone, open AIR and wait for LIVE. Tap Get Height, enter the four-letter ICAO code of a nearby airport (for example, ZUUU), and confirm. This sends the code to [NOAA Aviation Weather Center](https://aviationweather.gov/data/api/) over HTTPS. The app does not send GPS coordinates or pressure readings. No network request runs until you submit the code.

The estimate uses the latest matching METAR altimeter setting in hPa and the phone’s local pressure. It subtracts the ISA pressure altitude of the QNH reference from the pressure altitude at the phone. The result is an approximate altitude above mean sea level in metres and feet. The station code, QNH and observation time (UTC) are shown with the estimate. Choose a nearby reporting station yourself. The app does not check distance.

The reference stays in memory. Tap Get Height again to refresh it or switch airports. Reports older than two hours are excluded. Zero Height restarts the graph and resets relative height without changing the airport reference. Pause freezes local measurements. Demo readings cannot be used for this estimate.

Barometer bias, weather, temperature, pressurised cabins and distance from the station can all affect the estimate. For reference only. Do not use for flight navigation.

## Checks on macOS

Run from the project directory.

```sh
xcrun swiftc -parse-as-library Tricorder/Instrument.swift Tricorder/SensorScanner.swift Tests/InstrumentChecks.swift -o /tmp/tricorder-checks
/tmp/tricorder-checks
xcrun swiftc -parse-as-library Tricorder/AirportAltimeter.swift Tests/AirportChecks.swift -o /tmp/airport-checks
/tmp/airport-checks
xcrun swiftc -parse-as-library Tricorder/DepthMap.swift Tricorder/PointCloud.swift Tricorder/DepthScanner.swift Tests/DepthChecks.swift -o /tmp/depth-checks
/tmp/depth-checks
checks=$(mktemp -d)
cp Tricorder/Fonts/Antonio.ttf "$checks/"
xcrun swiftc -parse-as-library Tricorder/{Instrument,DepthMap,PointCloud,PointCloudView,DepthView,DepthPhoto,DepthScanner,InstrumentGraphics}.swift Tests/DepthPhotoChecks.swift -o "$checks/check-photos"
"$checks/check-photos"
```

## Previews

These layouts use generated readings.

![Portrait](Previews/Portrait.png)

![Landscape](Previews/Landscape.png)

![LiDAR demo](Previews/LiDAR.png)

![Point cloud demo](Previews/PointCloud.png)

## License

Tricorder’s source code is licensed under the [GNU General Public License, version 3 only](LICENSE) (`GPL-3.0-only`). If you distribute a modified version, you must license it under GPLv3 and make the corresponding source code available to recipients.

## Typography

The console uses [Antonio](https://github.com/google/fonts/tree/main/ofl/antonio) Regular. The font remains under the [SIL Open Font License 1.1](Tricorder/Fonts/Antonio-OFL.txt). The app bundles the font and its license for offline use. Help and error messages use the system font.
