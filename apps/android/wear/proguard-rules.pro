# R8 rules for the release build. kotlinx.serialization, Tink, Play services
# and AndroidX bring their own; these cover what they leave to the app.

# Our @Serializable classes: their generated serializers are looked up by name.
-keepattributes *Annotation*, InnerClasses, Signature
-keep,includedescriptorclasses class pro.downwind.wear.**$$serializer { *; }
-keepclassmembers class pro.downwind.wear.** {
    *** Companion;
}
-keepclasseswithmembers class pro.downwind.wear.** {
    kotlinx.serialization.KSerializer serializer(...);
}

# Tink's keys are protobuf-lite messages, read by field name.
-keepclassmembers class * extends com.google.crypto.tink.shaded.protobuf.GeneratedMessageLite {
    <fields>;
}
-dontwarn com.google.errorprone.annotations.**
-dontwarn javax.annotation.**
-dontwarn com.google.api.client.**
-dontwarn org.joda.time.**

# Crash reports still say which file and line.
-keepattributes SourceFile, LineNumberTable
