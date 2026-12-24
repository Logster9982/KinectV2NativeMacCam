# Kinect V2 Preview Branch

This branch is a demonstration I made to view only the RGB frames of the Kinect, it can be compiled and run without a developer account. It cannot be used as a webcam in this mode.
## Diagram
```
[Kinect v2]
    │
    ▼ (libusb + Metal / VideoToolbox)
[Host macOS App] ──► IOSurface-backed CVPixelBuffer
```

# Build Instructions:

1. Clone the git repo
2. Run the scripts/setup_deps.sh script to detect your system architecture and download the required 3rd party dependencies
3. Open the Xcode project file
4. Command-R (Build the File)
