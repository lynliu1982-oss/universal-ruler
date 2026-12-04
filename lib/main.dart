import 'package:flutter/material.dart';

import 'ruler_page.dart';

void main() {
  runApp(const UniversalRulerApp());
}

class UniversalRulerApp extends StatelessWidget {
  const UniversalRulerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '万能尺',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(useMaterial3: true),
      home: const RulerPage(),
    );
  }
}
