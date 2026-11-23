# Profile picture viewer

Own and other users' profile pictures share the same viewer. The initial image
fits within the available screen while retaining the original aspect ratio;
there is no fixed image panel or letterbox background. Download and close remain
in a floating toolbar above the image.

The gesture surface covers the screen, rather than the initial popup bounds.
Panning is unrestricted and zoomed content can expand past the initial picture
rectangle. At maximum zoom, one source-image pixel spans the longer viewport
dimension. This limit uses decoded image dimensions and logical layout units,
so it is independent of device pixel density. Pixels use nearest-neighbor
sampling when magnified beyond their native resolution.

Thumbnails remain visible while originals load, and the original's dimensions
replace the thumbnail's when it arrives. Escape/back, close, and tapping outside
the transformed image dismiss the popup.

Rendered widget captures with a synthetic 2:1 profile image:

- [Initial popup](../screenshots/profile-picture-popup.png)
- [Zoom extending across the viewport](../screenshots/profile-picture-zoom.png)

Regenerate captures manually on Linux:

```sh
TRACE_CAPTURE_FONT="$(fc-match -f '%{file}' sans)" flutter test \
  test/core/widgets/profile_picture_viewer_test.dart \
  --dart-define=CAPTURE_PROFILE_VIEWER=true
```

Normal tests do not write screenshots. Gesture tests cover portrait/landscape
pictures, phone/desktop viewports, high-DPI layout, zoom limits, and continuing
to pan outside the original image bounds.
