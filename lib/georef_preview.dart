import 'package:flutter/painting.dart';
import 'package:latlong2/latlong.dart';

import 'georef.dart';
import 'vector_engine.dart';

/// A bitmap pinned at three corners can only show an affine transform.
bool georefNeedsVertexPreview(GeorefModel model) =>
    model == GeorefModel.polynomial2 || model == GeorefModel.thinPlateSpline;

/// The one vector georeference step, used by both preview and Apply.
CompactVectorDataset georefVectorDataset(
  CompactVectorDataset source,
  LatLng Function(Offset point) transform,
) =>
    source.transformToGeographic(transform);
