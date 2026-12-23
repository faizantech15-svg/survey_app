import 'package:flutter/material.dart';
import 'survey_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'bhu_calculations.dart';

typedef BhuMapMeasurementCallback = void Function({required bool satellite});

class BhuMeterPage extends StatefulWidget {
  const BhuMeterPage({super.key, required this.onOpenMapMeasurement});

  final BhuMapMeasurementCallback onOpenMapMeasurement;

  @override
  State<BhuMeterPage> createState() => _BhuMeterPageState();
}

class _BhuMeterPageState extends State<BhuMeterPage> {
  static const _preferencePrefix = 'bhu_meter_';
  static const _tools = <({IconData icon, String title, Color color})>[
    (
      icon: Icons.change_history,
      title: "Heron's Triangle",
      color: Colors.cyanAccent
    ),
    (
      icon: Icons.grid_on,
      title: 'Parallel Plot',
      color: Colors.lightBlueAccent
    ),
    (
      icon: Icons.square_foot,
      title: 'Right Angle Triangle',
      color: Colors.amberAccent
    ),
    (icon: Icons.crop_square, title: 'Square Area', color: Colors.greenAccent),
    (
      icon: Icons.rectangle_outlined,
      title: 'Rectangle Area',
      color: Colors.orangeAccent
    ),
    (
      icon: Icons.swap_horiz,
      title: 'Unit Conversion',
      color: Colors.purpleAccent
    ),
    (
      icon: Icons.map_outlined,
      title: 'Map Measurement',
      color: Colors.tealAccent
    ),
    (
      icon: Icons.satellite_alt,
      title: 'Satellite Map Measure',
      color: Colors.pinkAccent
    ),
    (
      icon: Icons.calculate_outlined,
      title: 'Calculator Toggle',
      color: Colors.white70
    ),
  ];

  String _region = 'Bihar';
  String _unit = 'Meter';
  double _decimalPerKatha = SurveySettings.decimalPerKatha;
  /// Bihar mode ALWAYS follows the live app-wide value; only 'Custom' keeps its own.
  double get _effectiveDecimalPerKatha =>
      _region == 'Bihar' ? SurveySettings.decimalPerKatha : _decimalPerKatha;
  double? _kadiInFeet;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _region = prefs.getString('${_preferencePrefix}region') ?? 'Bihar';
      _unit = prefs.getString('${_preferencePrefix}unit') ?? 'Meter';
      _decimalPerKatha =
          prefs.getDouble('${_preferencePrefix}decimal_per_katha') ?? SurveySettings.decimalPerKatha;
      _kadiInFeet = prefs.getDouble('${_preferencePrefix}kadi_in_feet');
    });
  }

  Future<void> _saveSettings() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('${_preferencePrefix}region', _region);
    await prefs.setString('${_preferencePrefix}unit', _unit);
    await prefs.setDouble(
      '${_preferencePrefix}decimal_per_katha',
      _decimalPerKatha,
    );
    if (_kadiInFeet == null) {
      await prefs.remove('${_preferencePrefix}kadi_in_feet');
    } else {
      await prefs.setDouble('${_preferencePrefix}kadi_in_feet', _kadiInFeet!);
    }
  }

  double _toMeters(double value) {
    if (!value.isFinite || value <= 0) {
      throw ArgumentError('Enter a positive number.');
    }
    switch (_unit) {
      case 'Feet':
        return value * 0.3048;
      case 'Kadi':
        final kadiInFeet = _kadiInFeet;
        if (kadiInFeet == null || !kadiInFeet.isFinite || kadiInFeet <= 0) {
          throw ArgumentError(
            'Set the local Kadi-to-feet value in State / Unit Settings first.',
          );
        }
        return value * kadiInFeet * 0.3048;
      default:
        return value;
    }
  }

  String _areaSummary(double squareMeters) {
    final squareFeet = SurveySettings.sqFeet(squareMeters);
    final decimal = SurveySettings.decimal(squareMeters);
    final katha = decimal / _effectiveDecimalPerKatha;
    return '${squareMeters.toStringAsFixed(3)} m²  ·  '
        '${squareFeet.toStringAsFixed(2)} ft²  ·  '
        '${decimal.toStringAsFixed(4)} decimal  ·  '
        '${katha.toStringAsFixed(4)} Katha  ·  '
        '${(katha * 20).toStringAsFixed(2)} Dhur  ·  '
        '${(katha / 20).toStringAsFixed(4)} Bigha';
  }

  Future<void> _openCalculation({
    required String title,
    required List<String> fields,
    required double Function(List<double>) calculate,
  }) async {
    final controllers = fields.map((_) => TextEditingController()).toList();
    String? error;
    String? result;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 360,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < fields.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: TextField(
                        controller: controllers[i],
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: InputDecoration(
                          labelText: '${fields[i]} ($_unit)',
                          isDense: true,
                          border: const OutlineInputBorder(),
                        ),
                      ),
                    ),
                  if (error != null)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        error!,
                        style: const TextStyle(color: Colors.redAccent),
                      ),
                    ),
                  if (result != null)
                    Card(
                      color: const Color(0xFF1C2A36),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: SizedBox(
                          width: double.infinity,
                          child: Text(
                            result!,
                            style: const TextStyle(
                              color: Colors.greenAccent,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
            FilledButton(
              onPressed: () {
                final parsed = controllers
                    .map(
                        (controller) => double.tryParse(controller.text.trim()))
                    .toList();
                if (parsed.any((value) => value == null)) {
                  setDialogState(() {
                    error = 'Enter a valid number in every field.';
                    result = null;
                  });
                  return;
                }
                try {
                  final meters =
                      parsed.map((value) => _toMeters(value!)).toList();
                  final area = calculate(meters);
                  if (!area.isFinite || area <= 0) {
                    throw ArgumentError('The calculated area is not valid.');
                  }
                  setDialogState(() {
                    error = null;
                    result = _areaSummary(area);
                  });
                } on ArgumentError catch (exception) {
                  setDialogState(() {
                    error = exception.message?.toString() ?? 'Invalid values.';
                    result = null;
                  });
                }
              },
              child: const Text('Calculate'),
            ),
          ],
        ),
      ),
    );
    for (final controller in controllers) {
      controller.dispose();
    }
  }

  void _openTool(int index) {
    switch (index) {
      case 0:
        _openCalculation(
          title: "Heron's Triangle",
          fields: const ['Side A', 'Side B', 'Side C'],
          calculate: (sides) => BhuCalculations.heronAreaSquareMeters(
            sides[0],
            sides[1],
            sides[2],
          ),
        );
        return;
      case 1:
        _openCalculation(
          title: 'Parallel Plot',
          fields: const ['Base', 'Perpendicular height'],
          calculate: (values) => BhuCalculations.parallelPlotAreaSquareMeters(
            values[0],
            values[1],
          ),
        );
        return;
      case 2:
        _openCalculation(
          title: 'Right Angle Triangle',
          fields: const ['Perpendicular side A', 'Perpendicular side B'],
          calculate: (values) => BhuCalculations.rightTriangleAreaSquareMeters(
            values[0],
            values[1],
          ),
        );
        return;
      case 3:
        _openCalculation(
          title: 'Square Area',
          fields: const ['Side'],
          calculate: (values) =>
              BhuCalculations.squareAreaSquareMeters(values[0]),
        );
        return;
      case 4:
        _openCalculation(
          title: 'Rectangle Area',
          fields: const ['Length', 'Width'],
          calculate: (values) =>
              BhuCalculations.rectangleAreaSquareMeters(values[0], values[1]),
        );
        return;
      case 5:
        _openUnitConverter();
        return;
      case 6:
        widget.onOpenMapMeasurement(satellite: false);
        return;
      case 7:
        widget.onOpenMapMeasurement(satellite: true);
        return;
      case 8:
        _openCalculator();
        return;
    }
  }

  Future<void> _openUnitConverter() async {
    final valueController = TextEditingController();
    String kind = 'Length';
    String? error;
    String? result;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Unit Conversion'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  value: kind,
                  decoration: const InputDecoration(labelText: 'Measure type'),
                  items: const [
                    DropdownMenuItem(value: 'Length', child: Text('Length')),
                    DropdownMenuItem(value: 'Area', child: Text('Area')),
                  ],
                  onChanged: (value) => setDialogState(() {
                    kind = value ?? 'Length';
                    result = null;
                    error = null;
                  }),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: valueController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Value in $_unit',
                    border: const OutlineInputBorder(),
                  ),
                ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      error!,
                      style: const TextStyle(color: Colors.redAccent),
                    ),
                  ),
                if (result != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: SelectableText(result!),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
            FilledButton(
              onPressed: () {
                final input = double.tryParse(valueController.text.trim());
                if (input == null || !input.isFinite || input <= 0) {
                  setDialogState(() {
                    error = 'Enter a positive number.';
                    result = null;
                  });
                  return;
                }
                try {
                  final value = kind == 'Length'
                      ? _toMeters(input)
                      : _toSquareMeters(input);
                  setDialogState(() {
                    error = null;
                    result = kind == 'Length'
                        ? _lengthSummary(value)
                        : _areaSummary(value);
                  });
                } on ArgumentError catch (exception) {
                  setDialogState(() {
                    error = exception.message?.toString() ?? 'Invalid value.';
                    result = null;
                  });
                }
              },
              child: const Text('Convert'),
            ),
          ],
        ),
      ),
    );
    valueController.dispose();
  }

  double _toSquareMeters(double input) {
    switch (_unit) {
      case 'Feet':
        return input / BhuCalculations.squareFeetPerSquareMeter;
      case 'Kadi':
        final kadiInFeet = _kadiInFeet;
        if (kadiInFeet == null || !kadiInFeet.isFinite || kadiInFeet <= 0) {
          throw ArgumentError(
            'Set the local Kadi-to-feet value in State / Unit Settings first.',
          );
        }
        return input * kadiInFeet * kadiInFeet * 0.09290304;
      default:
        return input;
    }
  }

  String _lengthSummary(double meters) {
    final feet = meters / 0.3048;
    final kadi = _kadiInFeet == null ? null : feet / _kadiInFeet!;
    return '${meters.toStringAsFixed(3)} m  ·  ${feet.toStringAsFixed(3)} ft'
        '${kadi == null ? '' : '  ·  ${kadi.toStringAsFixed(3)} Kadi'}';
  }

  Future<void> _openSettings() async {
    final kathaController = TextEditingController(
      text: _effectiveDecimalPerKatha.toString(),
    );
    final kadiController = TextEditingController(
      text: _kadiInFeet?.toString() ?? '',
    );
    String region = _region;
    String? error;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('State / Unit Settings'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  value: region,
                  decoration:
                      const InputDecoration(labelText: 'State / region'),
                  items: const [
                    DropdownMenuItem(value: 'Bihar', child: Text('Bihar')),
                    DropdownMenuItem(
                      value: 'Custom',
                      child: Text('Custom conversion'),
                    ),
                  ],
                  onChanged: (value) =>
                      setDialogState(() => region = value ?? 'Bihar'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: kathaController,
                  enabled: region == 'Custom',
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Decimal per Katha',
                    helperText: region == 'Bihar'
                        ? 'Bihar: 1 Katha = ${SurveySettings.decimalPerKatha.toStringAsFixed(3)} decimal (${SurveySettings.laggiHath.toStringAsFixed(2)} hath laggi)'
                        : null,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: kadiController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Local Kadi length in feet',
                    helperText:
                        'Set the local standard to enable Kadi conversions.',
                  ),
                ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      error!,
                      style: const TextStyle(color: Colors.redAccent),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final decimalPerKatha = region == 'Bihar'
                    ? SurveySettings.decimalPerKatha
                    : double.tryParse(kathaController.text.trim());
                final kadiText = kadiController.text.trim();
                final kadiInFeet =
                    kadiText.isEmpty ? null : double.tryParse(kadiText);
                if (decimalPerKatha == null ||
                    !decimalPerKatha.isFinite ||
                    decimalPerKatha <= 0 ||
                    (kadiText.isNotEmpty &&
                        (kadiInFeet == null ||
                            !kadiInFeet.isFinite ||
                            kadiInFeet <= 0))) {
                  setDialogState(
                    () => error = 'Enter positive conversion values.',
                  );
                  return;
                }
                setState(() {
                  _region = region;
                  _decimalPerKatha = decimalPerKatha;
                  _kadiInFeet = kadiInFeet;
                });
                Navigator.pop(dialogContext);
                _saveSettings();
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    kathaController.dispose();
    kadiController.dispose();
  }

  Future<void> _openCalculator() async {
    final controller = TextEditingController();
    String? error;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Calculator'),
          content: SizedBox(
            width: 340,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: controller,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Expression',
                    errorText: error,
                  ),
                ),
                const SizedBox(height: 10),
                GridView.count(
                  crossAxisCount: 4,
                  shrinkWrap: true,
                  mainAxisSpacing: 4,
                  crossAxisSpacing: 4,
                  childAspectRatio: 1.45,
                  children: [
                    for (final key in const [
                      '7',
                      '8',
                      '9',
                      '÷',
                      '4',
                      '5',
                      '6',
                      '×',
                      '1',
                      '2',
                      '3',
                      '−',
                      '0',
                      '.',
                      '(',
                      ')',
                      'C',
                      '⌫',
                      '+',
                      '=',
                    ])
                      OutlinedButton(
                        onPressed: () {
                          if (key == 'C') {
                            controller.clear();
                            setDialogState(() => error = null);
                          } else if (key == '⌫') {
                            if (controller.text.isNotEmpty) {
                              controller.text = controller.text.substring(
                                0,
                                controller.text.length - 1,
                              );
                            }
                          } else if (key == '=') {
                            try {
                              final value = _ExpressionParser(
                                controller.text,
                              ).parse();
                              controller.text = value.toString();
                              setDialogState(() => error = null);
                            } on FormatException catch (exception) {
                              setDialogState(
                                () => error = exception.message,
                              );
                            }
                          } else {
                            final value = switch (key) {
                              '÷' => '/',
                              '×' => '*',
                              '−' => '-',
                              _ => key,
                            };
                            controller.text += value;
                            setDialogState(() => error = null);
                          }
                        },
                        child: Text(key),
                      ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Card(
              color: const Color(0xFF171E29),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Row(
                  children: [
                    const Icon(Icons.location_city, color: Colors.cyanAccent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _region == 'Bihar'
                            ? 'Bihar · 1 Katha = ${SurveySettings.decimalPerKatha.toStringAsFixed(3)} decimal (${SurveySettings.laggiHath.toStringAsFixed(2)} hath laggi)'
                            : 'Custom · 1 Katha = ${_decimalPerKatha.toStringAsFixed(3)} decimal',
                        maxLines: 2,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    DropdownButton<String>(
                      value: _unit,
                      underline: const SizedBox.shrink(),
                      items: const [
                        DropdownMenuItem(value: 'Meter', child: Text('Meter')),
                        DropdownMenuItem(value: 'Feet', child: Text('Feet')),
                        DropdownMenuItem(value: 'Kadi', child: Text('Kadi')),
                      ],
                      onChanged: (value) {
                        if (value == null) return;
                        setState(() => _unit = value);
                        _saveSettings();
                      },
                    ),
                    IconButton(
                      tooltip: 'State / Unit Settings',
                      onPressed: _openSettings,
                      icon: const Icon(Icons.tune, color: Colors.cyanAccent),
                    ),
                  ],
                ),
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(4, 8, 4, 10),
              child: Text(
                'Measurement Tools',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
              ),
            ),
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _tools.length,
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                crossAxisSpacing: 8,
                mainAxisSpacing: 8,
                childAspectRatio: 0.94,
              ),
              itemBuilder: (context, index) {
                final tool = _tools[index];
                return Card(
                  color: const Color(0xFF171E29),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => _openTool(index),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 9,
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(tool.icon, size: 29, color: tool.color),
                          const SizedBox(height: 7),
                          Text(
                            tool.title,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      );
}

class _ExpressionParser {
  _ExpressionParser(String source) : _source = source.replaceAll(' ', '');

  final String _source;
  int _index = 0;

  double parse() {
    if (_source.isEmpty) throw const FormatException('Enter an expression.');
    final value = _expression();
    if (_index != _source.length || !value.isFinite) {
      throw const FormatException('Invalid expression.');
    }
    return value;
  }

  double _expression() {
    var value = _term();
    while (_index < _source.length) {
      final operator = _source[_index];
      if (operator != '+' && operator != '-') break;
      _index++;
      final right = _term();
      value = operator == '+' ? value + right : value - right;
    }
    return value;
  }

  double _term() {
    var value = _factor();
    while (_index < _source.length) {
      final operator = _source[_index];
      if (operator != '*' && operator != '/') break;
      _index++;
      final right = _factor();
      if (operator == '/' && right == 0) {
        throw const FormatException('Cannot divide by zero.');
      }
      value = operator == '*' ? value * right : value / right;
    }
    return value;
  }

  double _factor() {
    if (_index >= _source.length) {
      throw const FormatException('Incomplete expression.');
    }
    final current = _source[_index];
    if (current == '+' || current == '-') {
      _index++;
      final value = _factor();
      return current == '-' ? -value : value;
    }
    if (current == '(') {
      _index++;
      final value = _expression();
      if (_index >= _source.length || _source[_index] != ')') {
        throw const FormatException('Missing closing parenthesis.');
      }
      _index++;
      return value;
    }
    final start = _index;
    var decimalPoints = 0;
    while (_index < _source.length &&
        ((_source.codeUnitAt(_index) >= 48 &&
                _source.codeUnitAt(_index) <= 57) ||
            _source[_index] == '.')) {
      if (_source[_index] == '.') decimalPoints++;
      if (decimalPoints > 1) {
        throw const FormatException('Invalid number.');
      }
      _index++;
    }
    if (start == _index) throw const FormatException('Expected a number.');
    final value = double.tryParse(_source.substring(start, _index));
    if (value == null || !value.isFinite) {
      throw const FormatException('Invalid number.');
    }
    return value;
  }
}
