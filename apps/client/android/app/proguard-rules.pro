# flutter_webrtc: libwebrtc calls these classes through JNI by name, so R8
# must not rename or strip them in release builds.
-keep class org.webrtc.** { *; }
-keep class com.cloudwebrtc.webrtc.** { *; }
