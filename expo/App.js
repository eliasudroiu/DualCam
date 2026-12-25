import React, { useEffect, useRef, useState } from "react";
import {
  ActivityIndicator,
  Alert,
  Pressable,
  SafeAreaView,
  StatusBar,
  StyleSheet,
  Text,
  View,
} from "react-native";
import { CameraView, useCameraPermissions, useMicrophonePermissions } from "expo-camera";
import * as MediaLibrary from "expo-media-library";

const MODES = ["VIDEO", "PHOTO", "DUAL"];

export default function App() {
  const camera = useRef(null);
  const [cameraPermission, requestCameraPermission] = useCameraPermissions();
  const [micPermission, requestMicPermission] = useMicrophonePermissions();
  const [mediaPermission, requestMediaPermission] = MediaLibrary.usePermissions();
  const [facing, setFacing] = useState("back");
  const [mode, setMode] = useState("PHOTO");
  const [flash, setFlash] = useState(false);
  const [zoom, setZoom] = useState(0);
  const [ready, setReady] = useState(false);
  const [recording, setRecording] = useState(false);
  const [busy, setBusy] = useState(false);
  const [lastSaved, setLastSaved] = useState("");

  useEffect(() => {
    if (mode === "DUAL") {
      Alert.alert(
        "Dual camera",
        "The DualCam interface is ready, but Expo Go only gives this app one camera feed at a time. Simultaneous front-and-back recording needs a custom native development build."
      );
      setMode("PHOTO");
    }
  }, [mode]);

  if (!cameraPermission) {
    return <View style={styles.permissionScreen}><ActivityIndicator color="#fff" /></View>;
  }

  if (!cameraPermission.granted) {
    return (
      <View style={styles.permissionScreen}>
        <Text style={styles.brand}>DUALCAM</Text>
        <Text style={styles.permissionTitle}>Your camera, your perspective.</Text>
        <Text style={styles.permissionText}>DualCam needs camera access to take photos and record videos.</Text>
        <Pressable style={styles.permissionButton} onPress={requestCameraPermission}>
          <Text style={styles.permissionButtonText}>Allow camera access</Text>
        </Pressable>
      </View>
    );
  }

  async function ensureMediaPermission() {
    let permission = mediaPermission;
    if (!permission?.granted) permission = await requestMediaPermission();
    if (!permission?.granted) {
      Alert.alert("Photos permission", "Allow DualCam to add captures to your Photos library.");
      return false;
    }
    return true;
  }

  async function saveToPhotos(uri, type) {
    try {
      if (!(await ensureMediaPermission())) return;
      await MediaLibrary.saveToLibraryAsync(uri);
      setLastSaved(type === "video" ? "VIDEO SAVED" : "PHOTO SAVED");
      setTimeout(() => setLastSaved(""), 2200);
    } catch (error) {
      Alert.alert("Couldn't save", error?.message ?? "Please try again.");
    }
  }

  async function takePhoto() {
    if (!camera.current || !ready || busy) return;
    setBusy(true);
    try {
      const photo = await camera.current.takePictureAsync({ quality: 1, skipProcessing: false });
      if (photo?.uri) await saveToPhotos(photo.uri, "photo");
    } catch (error) {
      Alert.alert("Photo failed", error?.message ?? "Please try again.");
    } finally {
      setBusy(false);
    }
  }

  async function toggleRecording() {
    if (!camera.current || !ready || busy) return;
    if (recording) {
      camera.current.stopRecording();
      setRecording(false);
      return;
    }
    if (!micPermission?.granted) {
      const result = await requestMicPermission();
      if (!result.granted) {
        Alert.alert("Microphone access", "Allow microphone access to record video with sound.");
        return;
      }
    }
    setRecording(true);
    try {
      const video = await camera.current.recordAsync({ maxDuration: 600 });
      if (video?.uri) await saveToPhotos(video.uri, "video");
    } catch (error) {
      Alert.alert("Recording failed", error?.message ?? "Please try again.");
    } finally {
      setRecording(false);
    }
  }

  function changeMode(nextMode) {
    if (recording || busy) return;
    if (nextMode === "DUAL") {
      Alert.alert(
        "Coming in the native build",
        "Expo Go cannot run both iPhone cameras simultaneously. We'll add true front-and-back recording in the next native version."
      );
      return;
    }
    setMode(nextMode);
  }

  const isVideo = mode === "VIDEO";

  return (
    <SafeAreaView style={styles.safe}>
      <StatusBar hidden />
      <View style={styles.cameraShell}>
        <CameraView
          ref={camera}
          style={StyleSheet.absoluteFill}
          facing={facing}
          mode={isVideo ? "video" : "picture"}
          zoom={zoom}
          flash={flash ? "on" : "off"}
          animateShutter
          onCameraReady={() => setReady(true)}
          onMountError={(event) => Alert.alert("Camera error", event.message)}
        />

        <View style={styles.topBar}>
          <Pressable style={styles.topButton} onPress={() => setFlash(!flash)}>
            <Text style={styles.topIcon}>{flash ? "⚡" : "ϟ̸"}</Text>
          </Pressable>
          <View style={styles.brandPill}>
            <View style={styles.brandDot} />
            <Text style={styles.brandText}>DUALCAM</Text>
          </View>
          <Pressable style={styles.topButton} onPress={() => setFacing(facing === "back" ? "front" : "back")}>
            <Text style={styles.topIcon}>⟳</Text>
          </Pressable>
        </View>

        <View style={styles.zoomRow}>
          {[0, 0.35, 0.68, 0.88].map((value, index) => (
            <Pressable key={value} onPress={() => setZoom(value)} style={[styles.zoomButton, Math.abs(zoom - value) < 0.02 && styles.zoomActive]}>
              <Text style={[styles.zoomText, Math.abs(zoom - value) < 0.02 && styles.zoomTextActive]}>
                {["1×", "1.5×", "2×", "3×"][index]}
              </Text>
            </Pressable>
          ))}
        </View>

        {!ready && <View style={styles.loading}><ActivityIndicator color="#fff" size="large" /></View>}
        {!!lastSaved && <View style={styles.savedToast}><Text style={styles.savedText}>✓  {lastSaved}</Text></View>}

        <View style={styles.bottomPanel}>
          <View style={styles.modePicker}>
            {MODES.map((item) => (
              <Pressable key={item} onPress={() => changeMode(item)} style={styles.modeItem}>
                <Text style={[styles.modeText, mode === item && styles.modeSelected]}>{item}</Text>
                {mode === item && <View style={styles.modeUnderline} />}
              </Pressable>
            ))}
          </View>

          <View style={styles.controls}>
            <Pressable style={styles.sideControl} onPress={() => Alert.alert("Your Photos", "Your captures are saved directly to the iPhone Photos app.")}>
              <View style={styles.galleryIcon}><Text style={styles.galleryGlyph}>▧</Text></View>
            </Pressable>

            <Pressable
              accessibilityRole="button"
              accessibilityLabel={isVideo ? (recording ? "Stop recording" : "Start recording") : "Take photo"}
              onPress={isVideo ? toggleRecording : takePhoto}
              disabled={!ready || busy}
              style={styles.shutterOuter}
            >
              <View style={[styles.shutterInner, isVideo && styles.videoShutter, recording && styles.recordingShutter]}>
                {busy && <ActivityIndicator color="#111" />}
              </View>
            </Pressable>

            <Pressable style={styles.sideControl} onPress={() => setFacing(facing === "back" ? "front" : "back")}>
              <Text style={styles.switchGlyph}>⟳</Text>
            </Pressable>
          </View>
          <Text style={styles.hint}>{recording ? "RECORDING · TAP TO STOP" : isVideo ? "TAP TO RECORD" : "TAP TO CAPTURE"}</Text>
        </View>
      </View>
    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  safe: { flex: 1, backgroundColor: "#000" },
  cameraShell: { flex: 1, backgroundColor: "#000", overflow: "hidden" },
  permissionScreen: { flex: 1, backgroundColor: "#090b10", alignItems: "center", justifyContent: "center", padding: 32 },
  brand: { color: "#fff", fontSize: 15, fontWeight: "800", letterSpacing: 4, marginBottom: 28 },
  permissionTitle: { color: "#fff", fontSize: 27, fontWeight: "700", textAlign: "center", marginBottom: 12 },
  permissionText: { color: "#a6abb6", fontSize: 15, textAlign: "center", lineHeight: 23, marginBottom: 28 },
  permissionButton: { backgroundColor: "#fff", paddingHorizontal: 25, paddingVertical: 15, borderRadius: 28 },
  permissionButtonText: { color: "#101116", fontWeight: "700", fontSize: 15 },
  topBar: { position: "absolute", top: 16, left: 20, right: 20, flexDirection: "row", alignItems: "center", justifyContent: "space-between" },
  topButton: { width: 44, height: 44, borderRadius: 22, backgroundColor: "rgba(0,0,0,0.38)", alignItems: "center", justifyContent: "center" },
  topIcon: { color: "#fff", fontSize: 25, fontWeight: "500" },
  brandPill: { flexDirection: "row", alignItems: "center", gap: 7, paddingHorizontal: 14, paddingVertical: 9, borderRadius: 20, backgroundColor: "rgba(0,0,0,0.38)" },
  brandDot: { width: 7, height: 7, borderRadius: 4, backgroundColor: "#66aaff" },
  brandText: { color: "#fff", fontSize: 11, fontWeight: "800", letterSpacing: 2.5 },
  zoomRow: { position: "absolute", top: "48%", alignSelf: "center", flexDirection: "row", padding: 5, borderRadius: 24, backgroundColor: "rgba(0,0,0,0.42)", gap: 5 },
  zoomButton: { minWidth: 42, height: 36, borderRadius: 19, alignItems: "center", justifyContent: "center" },
  zoomActive: { backgroundColor: "rgba(255,255,255,0.94)" },
  zoomText: { color: "#fff", fontSize: 12, fontWeight: "600" },
  zoomTextActive: { color: "#111" },
  loading: { ...StyleSheet.absoluteFillObject, alignItems: "center", justifyContent: "center" },
  savedToast: { position: "absolute", top: 75, alignSelf: "center", paddingHorizontal: 16, paddingVertical: 10, borderRadius: 20, backgroundColor: "rgba(0,0,0,0.65)" },
  savedText: { color: "#fff", fontWeight: "700", fontSize: 12, letterSpacing: 1 },
  bottomPanel: { position: "absolute", bottom: 0, left: 0, right: 0, paddingTop: 22, paddingBottom: 22, backgroundColor: "rgba(0,0,0,0.56)" },
  modePicker: { flexDirection: "row", justifyContent: "center", alignItems: "center", gap: 30, marginBottom: 20 },
  modeItem: { alignItems: "center", minWidth: 48 },
  modeText: { color: "rgba(255,255,255,0.62)", fontSize: 12, fontWeight: "700", letterSpacing: 1.2 },
  modeSelected: { color: "#fff" },
  modeUnderline: { height: 2, width: 18, borderRadius: 2, backgroundColor: "#fff", marginTop: 6 },
  controls: { flexDirection: "row", alignItems: "center", justifyContent: "space-evenly" },
  sideControl: { width: 54, height: 54, alignItems: "center", justifyContent: "center" },
  galleryIcon: { width: 36, height: 36, borderRadius: 9, borderWidth: 1.5, borderColor: "#fff", alignItems: "center", justifyContent: "center" },
  galleryGlyph: { color: "#fff", fontSize: 22 },
  switchGlyph: { color: "#fff", fontSize: 34 },
  shutterOuter: { width: 78, height: 78, borderRadius: 39, borderWidth: 4, borderColor: "#fff", alignItems: "center", justifyContent: "center" },
  shutterInner: { width: 62, height: 62, borderRadius: 31, backgroundColor: "#fff", alignItems: "center", justifyContent: "center" },
  videoShutter: { width: 58, height: 58, borderRadius: 29, backgroundColor: "#f33" },
  recordingShutter: { width: 28, height: 28, borderRadius: 7, backgroundColor: "#f33" },
  hint: { color: "rgba(255,255,255,0.72)", textAlign: "center", fontSize: 9, fontWeight: "700", letterSpacing: 1.8, marginTop: 16 },
});
