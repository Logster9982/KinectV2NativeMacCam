# Native Kinect V2 WebCam for MacOS Systems

This repository adds your Kinect V2 to your Apple Silicon/Intel (arm/x86) Mac computers using apple's native camera API with a CMIOExtension. It leverages libfreenect2-metal to wrap the RGBX frames from the camera into a CVPixelBuffer container. The program leverages Metal and the VideoToolBox to run as efficiently as possible on new MacOS systems

**How Its Made:**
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

[THATSWHATV2ISFOR.webm](https://github.com/user-attachments/assets/ae90200e-e02a-434c-bd95-19e6ac66b883)


# Install

Download the DMG and drag it to the`Applications` folder. This **must** be done as the SystemExtension will refuse to install **anywhere else**.

# Usage

Allow the SystemExtension to be installed for the KinectV2 to show as a native camera, then click on the icon in the menu bar and press `start kinect`.

# Uninstall

Just drag the application away and the system extension will automatically be removed as well. That way, nothing will be leftover!

# F.A.Q.

## Why use the KinectV2?

The KinectV2 has a very wide angle 1080p 30fps camera that exceeds the quality and FOV of other cameras such as the logitech c920. Used KinectV2's frequently go for 20 dollars online, and they can either use a 20 dollar adapter or be modded for dirt cheap to support PC's without hassle. This gives access to a 1080p 110º FOV camera at the lowest price point, and I genuinely think it looks better than regular webcams too.

## Does this support the Kinect V1 (Xbox 360)?

No, and it won't be supported becausethe two devices have next to nothing in common under the hood. A 360 Kinect only has a 480p stream that gets beaten by the last decade of webcams, so I have no will to make a seperate project for it.

## Does this support uncompressed frames?

Sadly it doesn't, the KinectV2 at a hardware level uses mJPEG for it's video frames. Despite using USB 3, it can't output uncompressed frames or use another compression system like YUY2 without rewriting the Kinect firmware. This project only takes the RGB frames outputted.

## What hardware acceleration is used

The App uses Metal and libjpeg-turbo to run the application. Videotoolbox jpeg isn't used as the current version in libfreenect2 crashes on apple silicon.

## Whats the minimum MacOS Version?

It is 15.0 Sequoia on Apple Silicon only for the release executable (DMG). Intel Macs will be supported soon alongside 14.0, I promise. In the meantime, any Intel Mac on MacOS 15 can use Xcode 26 to compile a version of KinectV2MacWebCam for MacOS 14 and up.

## Could earlier MacOS versions be supported?

Yes but at code sacrifices the further down you go. MacOS 14.0 simply needs the dylibs to be recompiled, and MacOS 13.0 Ventura is something I do want to hit for Intel users in the future, but I'd have to make calls to fallback to `Observable Objects` and `NSApp.activate` instead of the easier `@Observable` I have now. MacOS 12.3 Monterey is the hard limit and I'd have to completely replace the swiftUI with an AppKit fallback.

Anything past that doesn't support `CMIOExtension` which this project uses. At that point, an entirely new project using the legacy and unsupported `CoreMediaIO DAL` should be used, which would add support all the way back to 10.7 if it used OpenGL (Metal stops at 10.11).

I don't intend to make an AppKit UI fallback, so expect the project to cap at 13.0 Ventura. I'd recommend using OpenCore to run a more modern version of MacOS instead on affected devices.

## Why does building require a developer apple account?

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

If you don't want to do all that but still want to test a compile for dev purposes, there is a preview branch which simply shows a Kinect window you can compile.

## Could the application become plug-and-play instead of a menu bar application?

It *could*, but not with the way I wrote this. It leverages LibUSB and libfreenect2-metal to do the actual hard work of translating the Kinect to the Mac; whereas I just package the video frames in a way Apple likes. A complete rewrite of the underlying USB code in a dedicated CMIOExtension or with DriverKit would work, but is beyond the capabilities of myself. CMIO DAL Plugin's were deprecated after Sonoma so that is out of the question as well, making a CMIOExtension with a Sink Stream the easiest option. 

# Build Instructions:

Building the application (not running) requires Xcode 26 on MacOS 15.6+

1. Clone the git repo
2. Run the ci_scripts/ci_post_clone.sh script to detect your system architecture and download the required 3rd party dependencies
3. Open the Xcode project file
4. Command-R (Build the File)

(The `ci_post_clone.sh` script compiles both x86/arm versions with the exact versions used directly from the source for compatibility. To compile with existing home-brew taps for your arch only, use `single_arch.sh` which shrinks build from 10 seconds to 2 and makes the file size 6MB to 2MB)

# Licensing

This project uses the Apache License, Version 2.0.

## Third-Party Libraries & Notices

KinectV2NativeMacCam uses the following open-source libraries:

- **[libfreenect2](https://github.com/OpenKinect/libfreenect2)** — Licensed under the Apache License, Version 2.0
- **[libfreenect2-metal](https://github.com/hbmartin/libfreenect2-metal)** — Licensed under the Apache License, Version 2.0
- **[libusb](https://github.com/libusb/libusb)** — Dynamically linked under the GNU Lesser General Public License v2.1 or later (LGPL-2.1-or-later). Unmodified source code is available from the [libusb repository](https://github.com/libusb/libusb).
- **[libjpeg-turbo](https://github.com/libjpeg-turbo/libjpeg-turbo)** — Licensed under the IJG License, Modified (3-clause) BSD License, and zlib License. **This software is based in part on the work of the Independent JPEG Group.**

Full copyright notices and license texts for bundled binary distributions are included in [`THIRD PARTY NOTICES.md`](THIRD_PARTY_NOTICES.md). Libraries were dynamically linked for this project and 


