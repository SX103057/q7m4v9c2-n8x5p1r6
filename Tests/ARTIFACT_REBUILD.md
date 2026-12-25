# Artifact rebuild verification

This file records a rebuild trigger for validating the unsigned IPA artifact delivery path.

The iOS workflow builds the generic iOS device target, runs the existing smoke tests, packages `WorkshopDownloader-unsigned.ipa`, and uploads it as `WorkshopDownloader-unsigned-IPA`.

A successful CI run confirms packaging and upload. It does not replace signing or physical-device testing.
