# Native Kinect V2 WebCam for MacOS Systems

This repository adds your Kinect V2 to your Apple Silicon/Intel (arm/x86) Mac computers using apple's native camera API with a CMIOExtension. It leverages libfreenect2-metal to wrap the RGBX frames from the camera into a CVPixelBuffer container. The Program leverages Metal and the VideoToolBox in order to run with as little system resources as possible.

## Diagram
```
[Kinect v2]
    │
    ▼ (libusb + Metal / VideoToolbox)
[Host macOS App] ──► IOSurface-backed CVPixelBuffer
    │
    ▼ (CMSimpleQueue CMIO Sink Stream)
[Sandboxed CMIOExtension]
    │
    ▼ (CMIO Source Stream)
[Camera Application (OBS, Facetime, etc.)]
```

Video here

# F.A.Q.

## Why use the KinectV2?

The KinectV2 has a very wide angle 1080p 30fps camera that exceeds the quality and FOV of other cameras such as the logitech c920. Used KinectV2's frequently go for 20 dollars online, and they can either use a 20 dollar adapter or be modded to support PC's without hassle. 

## Why does the build require a developer apple account?

Sadly the build process requires a paid apple developer account as it uses a `sandboxed CMIO` extension to send the data to the OS camera list. If you disable System Integrity Protection and enable `amfi_get_out_of_my_way=1` in the MacOS recovery, it will work but compromises security. Here are the full settings:

1. Run MacOS recovery while booting (Arm Hold power button, Intel hold Command-R) and run the following commands: 
```
csrutil disable
nvram boot-args="amfi_get_out_of_my_way=0x1"
reboot
```
2. In regular MacOS, run `systemextensionsctl developer on`
3. Configure Xcode for ad-hoc signing:
- Select both the Host App target and the Camera Extension target → Signing & Capabilities → set Signing Certificate to Sign to Run Locally (and remove Hardened Runtime from the extension target).

- In Build Settings for both targets, click + → Add User-Defined Setting, name it AD_HOC_CODE_SIGNING_ALLOWED, and set to yes.
- Open the extension target's Info.plist and confirm NSSystemExtensionUsageDescription is present. 
- Remove $(TeamIdentifierPrefix) from CMIOExtensionMachServiceName so it uses your plain bundle identifier
- Verify in Build Settings that the extension's Product Name matches its full Bundle Identifier to prevent OSSystemExtensionErrorDomain Code=4.
- approve the camera extension in System Settings → General → Login Items & Extensions → Camera Extensions.

Otherwise a paid account gives you access

## Could the application become plug-and-play instead of a menu bar application?

It *could*, but not with the way I wrote this. It leverages LibUSB and libfreenect2 to do the actual hard work of translating the Kinect to the Mac; whereas I just package the video frames in a way Apple likes. A complete rewrite of the underlying USB code in a dedicated CMIOExtension or with DriverKit would work, but is beyond the capabilities of myself. CMIO DAL Plugin's were deprecated after Sonoma so that is out of the question as well, making a CMIOExtension with a Sink Stream the easiest option. 


Build Instructions:

1. Clone the git repo
2. Run the scripts/setup_deps.sh script to detect your system architecture and download the required 3rd party dependencies
3. Open the Xcode project file
4. Command-R (Build the File)
