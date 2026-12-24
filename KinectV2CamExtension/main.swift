//
//  main.swift
//  KinectV2CamExtension
//
//  Created by Logan A. on 12/23/26.
//

import CoreMediaIO
import Foundation

let providerSource = KinectVirtualCameraProvider(clientQueue: nil)
CMIOExtensionProvider.startService(provider: providerSource.provider)

CFRunLoopRun()
