/// The cat mascot from the "Members Cross Application" logo
/// (`ca_comp_logo.svg`), extracted as a [ShapeSource] sample.
///
/// The three contours below are transcribed directly from the SVG's two
/// yellow (`#FFBD32`) `<path>` elements: the tail/body curl, the outer
/// silhouette (head, ears, legs — its thin leg-gap cutouts are carried by
/// the outline's own self-intersecting winding, exactly as authored in the
/// SVG), and the small eye contour, which nests inside the silhouette with
/// opposite winding and so renders as a hole. All three are authored in the
/// SVG's own Y-down coordinate space, hence `flipY: true` below.
///
/// The tail was authored (as a separate `<path>`) winding opposite to the
/// silhouette — harmless in the source SVG, where each `<path>` fills
/// independently, but fatal once both land as solid contours in one
/// `ui.Path`: nonzero-fill cancels out the region where they overlap (the
/// tail tucking into the back), biting a notch out of the tail. `.reversed()`
/// flips its winding to match the silhouette's — same shape, but now the
/// overlap adds instead of cancels.
library;

import 'package:glyph_path/glyph_path.dart';
import 'package:text_morph_flutter/text_morph_flutter.dart';

final ShapeSource catShape = ShapeSource(
  <Contour>[_catTail, _catSilhouette, _catEye],
  flipY: true,
);

Contour _contourOf(List<PathCommand> commands) {
  final ({WindingDirection winding, double signedArea}) w =
      computeWindingResult(commands);
  return Contour(commands: commands, winding: w.winding, signedArea: w.signedArea);
}

final Contour _catTail = _contourOf(<PathCommand>[
  MoveTo(28.9465, 58.8638),
  CubicTo(14.7314, 58.8638, 3.1062, 47.2386, 3.1062, 32.9614),
  CubicTo(3.1062, 18.6842, 14.7314, 7.12109, 28.9465, 7.12109),
  CubicTo(30.2123, 7.12109, 31.2374, 8.14616, 31.2374, 9.41197),
  CubicTo(31.2374, 10.6778, 30.2123, 11.7028, 28.9465, 11.7028),
  CubicTo(17.2009, 11.7028, 7.62194, 21.2818, 7.62194, 33.0274),
  CubicTo(7.62194, 44.773, 17.2009, 54.3519, 28.9465, 54.3519),
  CubicTo(30.2123, 54.3519, 31.2374, 55.377, 31.2374, 56.6428),
  CubicTo(31.2374, 57.9086, 30.2123, 58.8715, 28.9465, 58.8715),
  LineTo(28.9465, 58.8638),
  ClosePath(),
]).reversed();

final Contour _catSilhouette = _contourOf(<PathCommand>[
  MoveTo(67.3166, 8.26655),
  CubicTo(63.2202, 8.08406, 66.8351, 4.53126, 58.2812, 4.11192),
  CubicTo(57.6794, 1.82104, 57.0154, -3.5994, 53.7616, 3.63045),
  CubicTo(52.5579, 6.16206, 52.4376, 6.88426, 51.6532, 7.72684),
  CubicTo(50.8689, 8.56942, 49.1177, 11.2874, 49.242, 15.9779),
  CubicTo(49.2808, 17.364, 48.7605, 18.9909, 47.0132, 18.9909),
  CubicTo(31.4353, 18.9909, 23.7356, 20.9557, 18.4394, 27.5953),
  CubicTo(14.2033, 32.907, 12.2385, 40.9989, 12.8598, 48.2054),
  CubicTo(12.9802, 54.4102, 18.0395, 59.287, 24.2443, 59.287),
  LineTo(33.5553, 59.287),
  CubicTo(34.0329, 56.1381, 33.1981, 52.7522, 30.6898, 49.8906),
  CubicTo(28.7018, 47.6618, 25.9294, 46.2756, 22.9785, 45.8563),
  CubicTo(29.9055, 44.9516, 35.7491, 50.737, 35.7491, 57.6019),
  CubicTo(35.7491, 58.1727, 35.7025, 58.7357, 35.6249, 59.287),
  LineTo(44.4855, 59.287),
  CubicTo(38.735, 56.9301, 35.0619, 50.4186, 36.4713, 43.8683),
  CubicTo(37.7371, 37.3645, 44.0623, 32.4217, 50.6282, 33.2681),
  CubicTo(44.6641, 33.9321, 39.4844, 38.3896, 38.4593, 44.2915),
  CubicTo(37.1897, 50.8923, 41.0997, 57.0233, 47.087, 59.2909),
  LineTo(52.9151, 59.2909),
  CubicTo(46.8346, 44.905, 49.4866, 35.0775, 59.4189, 28.3292),
  CubicTo(61.9117, 26.6363, 63.7094, 22.4544, 62.731, 20.3771),
  CubicTo(61.9233, 18.6648, 62.2495, 16.9447, 63.4532, 16.2225),
  CubicTo(67.006, 14.1141, 68.8736, 12.1261, 67.3088, 8.27044),
  LineTo(67.3166, 8.26655),
  ClosePath(),
]);

final Contour _catEye = _contourOf(<PathCommand>[
  MoveTo(63.822, 9.2295),
  CubicTo(63.3406, 9.2295, 62.9173, 8.80627, 62.9173, 8.3248),
  CubicTo(62.9173, 7.84332, 63.3406, 7.4201, 63.822, 7.4201),
  CubicTo(64.3035, 7.4201, 64.7267, 7.84332, 64.7267, 8.3248),
  CubicTo(64.7267, 8.80627, 64.3035, 9.2295, 63.822, 9.2295),
  ClosePath(),
]);
