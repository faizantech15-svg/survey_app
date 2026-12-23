import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;

/// Everything the rover marker draws. A record, so identical fixes
/// do not notify listeners.
typedef RoverPose = ({
  double lat,
  double lon,
  double? heading, // degrees; null while standing still
  double hAcc,
  Color color,
});

/// Interpolates bearings the short way round (350 -> 10 goes through 0).
double lerpBearing(double from, double to, double t) =>
    (from + ((to - from + 540) % 360 - 180) * t) % 360;

/// Rover dot + accuracy circle. Only this subtree rebuilds during the glide.
class RoverMarkerLayer extends StatefulWidget {
  const RoverMarkerLayer({super.key, required this.pose});

  final ValueListenable<RoverPose?> pose;

  @override
  State<RoverMarkerLayer> createState() => _RoverMarkerLayerState();
}

class _RoverMarkerLayerState extends State<RoverMarkerLayer>
    with SingleTickerProviderStateMixin {
  static const Duration _glide = Duration(milliseconds: 250);
  // Larger moves (source switch, first real fix) snap instead of sliding.
  static const double _snapDegrees = 0.0005; // about 50 m

  late final AnimationController _anim =
      AnimationController(vsync: this, duration: _glide, value: 1);
  RoverPose? _from;
  RoverPose? _to;

  @override
  void initState() {
    super.initState();
    _from = _to = widget.pose.value;
    widget.pose.addListener(_onPose);
  }

  @override
  void didUpdateWidget(covariant RoverMarkerLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.pose, widget.pose)) {
      oldWidget.pose.removeListener(_onPose);
      widget.pose.addListener(_onPose);
      _onPose();
    }
  }

  @override
  void dispose() {
    widget.pose.removeListener(_onPose);
    _anim.dispose();
    super.dispose();
  }

  void _onPose() {
    final next = widget.pose.value;
    final shown = _current;
    final snap = next == null ||
        shown == null ||
        (next.lat - shown.lat).abs() > _snapDegrees ||
        (next.lon - shown.lon).abs() > _snapDegrees;
    setState(() {
      _from = snap ? next : shown;
      _to = next;
    });
    if (snap) {
      _anim.value = 1;
    } else {
      _anim.forward(from: 0);
    }
  }

  RoverPose? get _current {
    final a = _from;
    final b = _to;
    if (a == null || b == null) return b;
    final t = _anim.value;
    final ha = a.heading;
    final hb = b.heading;
    return (
      lat: a.lat + (b.lat - a.lat) * t,
      lon: a.lon + (b.lon - a.lon) * t,
      heading: ha == null || hb == null ? hb : lerpBearing(ha, hb, t),
      hAcc: b.hAcc,
      color: b.color,
    );
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: AnimatedBuilder(
          animation: _anim,
          builder: (context, _) {
            final p = _current;
            if (p == null) return const SizedBox.shrink();
            final point = LatLng(p.lat, p.lon);
            final heading = p.heading;
            return Stack(
              fit: StackFit.expand,
              children: [
                if (p.hAcc < 90.0)
                  CircleLayer(
                    circles: [
                      CircleMarker(
                        point: point,
                        radius: p.hAcc.clamp(0.05, 50.0),
                        useRadiusInMeter: true,
                        color: p.color.withOpacity(0.16),
                        borderColor: p.color.withOpacity(0.75),
                        borderStrokeWidth: 1.5,
                      ),
                    ],
                  ),
                MarkerLayer(
                  markers: [
                    Marker(
                      point: point,
                      width: 44,
                      height: 44,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          if (heading != null)
                            Transform.rotate(
                              angle: heading * 0.017453292519943295,
                              child: Align(
                                alignment: Alignment.topCenter,
                                child: Icon(Icons.arrow_drop_up,
                                    size: 18, color: p.color),
                              ),
                            ),
                          Container(
                            width: 30,
                            height: 30,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: p.color.withOpacity(0.24),
                              border: Border.all(color: p.color, width: 2.4),
                              boxShadow: [
                                BoxShadow(
                                  color: p.color.withOpacity(0.45),
                                  blurRadius: 10,
                                ),
                              ],
                            ),
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: p.color,
                              ),
                              child: const SizedBox.square(dimension: 8),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      );
}
