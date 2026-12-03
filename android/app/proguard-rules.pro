# Flutter's Gradle plugin adds this file to the release build type by itself.

# LiteRT-LM reaches its Kotlin classes from JNI (GemmaBridge).
-keep class com.google.ai.edge.litertlm.** { *; }

# WorkManager creates its Room database implementation by class name at
# startup. R8 removes this generated no-argument constructor otherwise,
# causing InitializationProvider to crash before MainActivity can start.
-keep class androidx.work.impl.WorkDatabase_Impl {
    public <init>();
}
