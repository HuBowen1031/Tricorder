# Tricorder 0.11

**Disclaimer** — Tricorder is an independent project inspired by *Star Trek*. It is not affiliated with, sponsored by, or endorsed by CBS.

Native SwiftUI instruments for iPhone and iPad running iOS 17 or later. Open Tricorder.xcodeproj in Xcode 16 or later, select your signing team and physical iPhone, and press Command-R. The macOS build uses generated motion, pressure and depth data marked DEMO. Sound uses the real microphone on both platforms. No package dependencies are required.

| Tab | Readout | History |
| --- | --- | --- |
| MAG | Calibrated magnetic field in µT | Magnitude or individual X, Y, Z components |
| ACCEL | Acceleration including gravity in g | Magnitude or individual X, Y, Z components |
| GYRO | Angular speed in degrees per second | Magnitude or signed X, Y, Z rates |
| LEVEL | Tilt from the screen facing upward | Tilt, pitch or roll in degrees |
| AIR | Local pressure in hPa and relative height in metres | Pressure or height |
| LIDAR | Target range or two-point span in metres | Depth map or interactive 3D point cloud |
| SOUND | Pitch, note, waveform, RMS and peak levels | Live spectrum and saved voice recordings with timed transcripts |
| NAV | Heading, target bearing, speed and altitude | Named hikes, offline retracing, 2D contours and 3D terrain |

Swipe the instrument row horizontally to reach more tools on narrow screens. Tap TR-01 for the current instrument's instructions. The chart covers up to 12 seconds of active scanning for motion and 60 seconds for Air. Motion requests 15 samples per second. The barometer uses the system delivery rate. Graphs use sample timestamps.

Pause freezes the graph. Resume excludes movement during the pause from the height change. Reset and switching tabs both start a new trace and establish a new height reference. Motion and pressure sampling stop when inactive. Motion and pressure readings stay in memory.

Air may request Motion & Fitness permission. If access is unavailable, check Settings → Privacy & Security → Motion & Fitness. If a sensor fails, demo mode is optional and explicitly labeled. Switch tabs or tap TR-01 to return to live measurements on iPhone.

## Navigation on iPhone

Swipe to **NAV** and tap **Locate**. Allow precise location while using Tricorder. The header shows horizontal accuracy and heading. A gray dot or STALE status means the position is questionable. The app needs a fix within 15 seconds and horizontal accuracy of 50 m or better to start a track or save a mark.

### Record and reopen a hike

1. Tap **Hikes → New Hike**, enter a name and tap **Create**. Return to the map and tap **Track**. If no hike is selected, Track creates one named with the current date and time. Choose **Offline trail only** in Setup before locating to avoid online layers and region lookups.
2. Tap the **flag** to save a numbered mark. Open **Hikes → Saved marks** and tap the pencil to name it. The coral line is the recorded trail. Tracking continues on other tabs and while locked. The red NAV indicator returns to the map. Force-quitting ends tracking.
3. **Stop** pauses tracking. **Resume** starts a separate part. Large GPS gaps and implausible jumps also split the trail. Use **Finish hike** in Hikes to protect the route from accidental additions. **Reopen for tracking** allows you to resume it.
4. **Hikes** shows the selected trail north-up, including its start, end and marks. Tap the pencil to rename it, or select a different hike below the overview. Stop recording or end Retrace before switching or deleting. Delete requires confirmation and affects only the selected hike.

The overview uses mint for the start, coral for the end, orange for marks and white for your current fix when in view. Track time sums the intervals between saved points within each part. Estimated ascent and descent ignore changes below 5 m and skip readings with vertical uncertainty over 20 m. GPS noise can still affect the totals.

The previous 0.10 trail appears as **Saved hike**. Tricorder keeps its original log in place and stores hikes in local Application Support, excluded from backups. An unreadable record creates a break in the route.

### Retrace offline

Stop recording. Open **Hikes** and tap **Retrace** for the part you want to follow back. Choose by start time and distance. Retrace uses local data and location updates with no basemap, geocoding or terrain requests. The outward trail stays unchanged. Live guidance runs while viewing NAV. Use **HDG / N UP** for heading-up or north-up, and **+ / −** or pinch to zoom.

* Follow the **mint** path back. **To part start** measures distance along the selected part. **Off path** is the estimated distance from the recorded line. **Next** is a bearing to a point up to 12 m ahead on that line. A turn arrow appears when heading is available. Bearings are hidden within the position uncertainty.
* At an ambiguous crossing, tap **Choose leg** and select by the time you passed the crossing and distance remaining. For an out-and-back hike the same place can occur more than once.
* Stale fixes, accuracy worse than 25 m, ambiguous matches and off-trail positions suspend direction cues. Check the route overview in Hikes. A recording gap ends guidance. No connection between parts is inferred.
* **End Retrace** returns to normal NAV and its previous online layer settings. For a single point, open **Hikes → Saved marks** and tap **Direct bearing to M1** for the mark you want. This also works on finished hikes with no recorded distance. The sliders button on the map’s left edge opens **Setup → Trail / Direct Bearing → Target** for Start or any mark. The orange dashed line can cross obstacles. Use the recorded path and check your surroundings.

### Compass and SKY

* **TN / MN** switches between true and magnetic headings and bearings. The map rotates with the top edge of the display. N UP indicates true heading is unavailable. Setup shows both headings, course over ground, coordinates and fix time.
* **2D / 3D** switches between a contour map and an interactive 3D window. In 2D the outer ring shows the selected radius, the inner ring half of it. Pinch or use + and − to change radius from 100 m to 20 km. The compass overlays the 3D view. Adjust the viewing angle in Setup.
* **GND / SKY** adds the phone horizon, ground speed in knots, altitude in feet and estimated vertical speed. In portrait, the flight display is above the map. In landscape, it is on the left. When opening SKY, hold the phone at your normal viewing angle for half a second. **Auto Zero** sets pitch and bank once and keeps that reference while you move. Tap **Zero** for a manual reference and **Reset** to return to the selected mode. A manual reference lasts until reset or app restart. Disable auto-zero in Setup for the original flat reference. These controls leave LEVEL and compass heading unchanged. Do not use these experimental displays for flight navigation.

### Explore ahead in 3D

Tap **2D** on the left rail to open the 3D window. Drag the ground down to see farther ahead, or sideways to look around. The crosshair marks the view center. **View** shows its distance and true bearing from the phone. Tap **Center** to follow the phone again. Panning leaves tracking, saved marks and the navigation target unchanged.

* **City** opens by default when MapKit is enabled. Zoom in for street names, places and buildings where available. Switch to **Terrain** to inspect the same location using elevation samples.
* The **3D compass ring** tilts with the ground, appearing flatter at low viewing angles. Ticks mark 5° of bearing and labels stay upright. The mint triangle marks the forward direction. The orange dot shows the target bearing from your location, even when you pan. Without a true heading, the view stays north-up.
* **Terrain** draws individual points coloured by elevation, from indigo at the low end through green to orange at the high end. **Ground** is the estimated elevation at the center in metres. Taller windows show the local colour scale when the elevation span is at least 4 m. NAV loads extra ground around the window for turns and short pans. Low viewing angles cover more ground and may download more tiles. Longer pans load terrain after you release the drag.
* Tap **Relief** in the lower left to exaggerate small height differences. **Auto** adapts to the elevation range. Choose **1×** for true scale or **2×, 5×, 10× or 20×** to amplify slopes. Exaggeration also magnifies errors. The numerical elevations and recorded hike statistics stay unchanged.
* **Setup → Terrain → 3D smoothing** softens spikes in the point cloud for any terrain source. Choose **Off** (default), **Light** or **Strong**. The setting is saved and changes only the displayed shape. Strong can hide small ridges. Point colours, the Ground reading, 2D contours and saved hikes retain the original values.

### Map alignment and terrain

Core Location fixes, saved tracks, bearings and terrain queries use WGS-84. Auto checks the country with Apple when needed and applies an approximate GCJ-02 offset to the MapKit center in mainland China. Terrain and tracks are drawn in a local east/north frame around that center. If roads appear shifted, check the WGS-84 and GCJ-02 overrides against a known landmark. Changing the display datum leaves the recorded coordinates untouched.

The iPhone map uses Apple MapKit for roads and places. Turn it off in Setup to isolate contours. Map and terrain requests can reveal the area being viewed to their providers. The app does not upload a trail file. Use **Offline trail only** to disable online layers before using Locate.

* **Mapzen** is the default option without a token. It uses [Mapzen Terrain Tiles on AWS](https://registry.opendata.aws/terrain-tiles/) with [source credits](https://github.com/tilezen/joerd/blob/master/docs/attribution.md).
* **Copernicus DEM** uses the public [GLO-90 surface model](https://registry.opendata.aws/copernicus-dem/) without a token. Choose it under **Setup → Terrain source**. In 3D, switch from **City** to **Terrain**. The [tiles](https://copernicus-dem-90m.s3.amazonaws.com/readme.html) cover one degree each and can be several MB. Samples are roughly 90 m apart and may include trees and buildings. Produced using Copernicus WorldDEM™-90 © DLR e.V. 2010–2014 and © Airbus Defence and Space GmbH 2014–2018 provided under COPERNICUS by the European Union and ESA, all rights reserved.
* **Cesium ion** uses Cesium World Terrain, asset 1. Choose it in Setup and enter a [read-only access token](https://ion.cesium.com/tokens) with assets:read permission limited to this asset. The app stores the token in the device Keychain. Never commit a token to the project. Remove it in Setup to return to Mapzen.
* NAV reuses up to ten recent terrain grids in memory. It also caches public Mapzen and Copernicus tiles on the device (64 MB for Mapzen and 192 MB for Copernicus, seven days of reuse). Tile coordinates can reveal areas viewed. Authenticated Cesium data stays in memory. **Setup → Reload terrain** requests fresh data in 2D or Terrain. New areas need connectivity, and the system can evict cached files. There is no offline map pack. The terrain display interpolates existing elevation data, so a smaller range may not reveal finer detail. Elevation references vary by provider. Contours may differ from the phone’s altitude. Carry an independent map for hiking.

## Sound

Open **SOUND** and select **Acoustics** or **Voice**. Tricorder asks for microphone access when you first tap Listen or Record.

* **Acoustics** — Tap **Listen** and sustain a single note. The display estimates pitch from 50 to 1,500 Hz, the nearest note and cents from it (A4 = 440 Hz). Compare it to the strongest frequency in the 64-band spectrum. A harmonic may be stronger than the fundamental. **Hold** stops the microphone and freezes the last reading. **Reset Peak** clears the peak hold. No audio file is saved.
* The waveform uses automatic vertical gain. RMS and peak levels are in dBFS, relative to digital full scale. Microphone gain and the input device affect these values. Measuring room sound pressure in dB SPL would require calibration.
* **Voice** — Select the spoken language using the globe, tap **Record**, then **Stop**. The app saves an AAC recording and begins on-device transcription. Play or scrub the recording while waiting. Tap any timestamped line to play from that point. The current line is highlighted during playback.
* Choose a previous recording from the folder menu. To retry with another language, select it and tap **Transcribe**. The trash button removes the selected recording and its transcript after confirmation.

Recordings and transcripts are stored in the app’s local Application Support folder and excluded from backups. Tricorder does not send audio to a server. On supported systems the first transcription in a language may download an Apple speech model. If recognition is unavailable or permission is denied, the audio remains playable. Build with Xcode 26 or later for SpeechAnalyzer support. Earlier systems use the on-device speech recognizer where available.

Recording is foreground-only. Switching modes or instruments, opening help or backgrounding the app stops capture. Reopen an interrupted recording and tap **Transcribe** to process it.

### Export a voice log

In **SOUND → Voice**, choose a recording, wait for transcription to finish and tap the share icon beside the timer. Choose **Export movie and SRT**. Keep the app open during rendering, then share both files or save either one individually before tapping **Done**. Exporting without a transcript produces a movie without captions.

* The 720p, 30 fps H.264 MOV shows the mix's 64-band spectrum, waveform and levels. Captions use Antonio with system fallback for missing characters. The editable UTF-8 SRT uses the same timings. Editing it leaves the captions already rendered into the movie unchanged.
* New recordings request stereo when available. Hold the phone in the same orientation throughout a take. **STEREO** indicates two input channels. iOS supplies a directional stereo image from the microphone array. The two channels do not identify specific physical microphones.
* Stereo movies have three selectable AAC tracks in order. **Mix** plays by default and averages the two channels. **Left** and **Right** isolate each recorded channel. Use a player with audio track selection and keep the original MOV when transferring it. Mono recordings, including older voice logs, export one track.
* The movie and SRT are temporary local files until you share or save them. Closing the export sheet removes the temporary copies. Your original audio and transcript stay in Voice.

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
xcrun swiftc -parse-as-library Tricorder/{Acoustics,VoiceLog}.swift Tests/SoundChecks.swift -o /tmp/sound-checks
/tmp/sound-checks
xcrun swiftc -parse-as-library Tricorder/{Acoustics,VoiceLog,SpectrumFrame,VoiceExport}.swift Tests/VoiceExportChecks.swift -o /tmp/voice-export-checks
/tmp/voice-export-checks
xcrun swiftc -parse-as-library Tricorder/{NavGeometry,NavHikes,NavRetrace,NavTerrain,NavCopernicus}.swift Tests/NavChecks.swift -o /tmp/nav-checks
/tmp/nav-checks
checks=$(mktemp -d)
cp Tricorder/Fonts/Antonio.ttf "$checks/"
xcrun swiftc -parse-as-library Tricorder/{Instrument,DepthMap,PointCloud,PointCloudView,DepthView,DepthPhoto,DepthScanner,InstrumentGraphics}.swift Tests/DepthPhotoChecks.swift -o "$checks/check-photos"
"$checks/check-photos"
```

Pass `--online` to `/tmp/nav-checks` to also test public Mapzen terrain at Mount Emei and Copernicus DEM at Chengdu Shuangliu, including the tile boundary at 104° E.

If the test host lacks a system AAC encoder, pass a one-second AAC .m4a file as the first argument to the sound checks.

## Previews

The navigation previews use a synthetic trail and device readings on Mount Emei terrain from [Mapzen Terrain Tiles](https://github.com/tilezen/joerd/blob/master/docs/attribution.md). The Mac preview omits the iPhone road layer.

<img src="Previews/NavGround.png" alt="Heading-up contours with trail" width="320"> <img src="Previews/NavTerrain.png" alt="Elevation-coloured terrain points with a compass ring" width="320">

![Sky view in landscape](Previews/NavSky.png)

The following layouts use generated readings.

![Portrait](Previews/Portrait.png)

![Landscape](Previews/Landscape.png)

![LiDAR demo](Previews/LiDAR.png)

![Point cloud demo](Previews/PointCloud.png)

## License

Tricorder’s source code is licensed under the [GNU General Public License, version 3 only](LICENSE) (`GPL-3.0-only`). If you distribute a modified version, you must license it under GPLv3 and make the corresponding source code available to recipients.

## Typography

The console uses [Antonio](https://github.com/google/fonts/tree/main/ofl/antonio) Regular. The font remains under the [SIL Open Font License 1.1](Tricorder/Fonts/Antonio-OFL.txt). The app bundles the font and its license for offline use. Help and error messages use the system font.
