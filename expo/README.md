# DualCam Expo Go prototype

This is the Expo Go prototype for DualCam. It includes a native-feeling camera interface, front/back switching, flash toggle, zoom presets, photo capture, video recording, and saving captures to the iPhone Photos library.

## Run it on an iPhone

1. Install Node.js LTS on the Mac if it is not already installed.
2. In Terminal, create a fresh Expo project using the current Expo SDK:
   `npx create-expo-app@latest DualCamExpo --template blank`
3. Open the new folder:
   `cd DualCamExpo`
4. Install the camera and media-library packages that match the installed Expo SDK:
   `npx expo install expo-camera expo-media-library`
5. Replace the generated `App.js` with the `App.js` from this folder.
6. Start Expo:
   `npx expo start --tunnel`
7. Open Expo Go on the iPhone and scan the QR code.

Expo Go supports one active camera feed at a time. The DUAL mode is therefore shown as a placeholder with an explanation. True simultaneous front-and-back capture requires a custom native development build and cannot be enabled by JavaScript inside Expo Go.
