import 'package:flutter_test/flutter_test.dart';
import 'package:universal_ruler/ppi_table.dart';
import 'package:universal_ruler/ruler_service.dart';

void main() {
  test('460ppi @3x 约为 6.04 逻辑像素/毫米', () {
    expect(pxPerMmFromPpi(460, 3), closeTo(6.04, 0.01));
  });

  test('476ppi @3x 约为 6.25 逻辑像素/毫米', () {
    expect(pxPerMmFromPpi(476, 3), closeTo(6.25, 0.01));
  });

  test('326ppi @2x 约为 6.42 逻辑像素/毫米', () {
    expect(pxPerMmFromPpi(326, 2), closeTo(6.42, 0.01));
  });

  test('无效输入返回默认值', () {
    expect(pxPerMmFromPpi(0, 3), kDefaultPxPerMm);
    expect(pxPerMmFromPpi(460, 0), kDefaultPxPerMm);
  });

  test('PPI 表覆盖 iPhone 12–17 主流机型', () {
    expect(iphonePpiTable['iPhone13,2']?.name, 'iPhone 12');
    expect(iphonePpiTable['iPhone13,1']?.ppi, 476);
    expect(iphonePpiTable['iPhone14,3']?.ppi, 458);
    expect(iphonePpiTable['iPhone17,2']?.name, 'iPhone 16 Pro Max');
    expect(iphonePpiTable['iPhone17,5']?.name, 'iPhone 16e');
    expect(iphonePpiTable['iPhone18,1']?.name, 'iPhone 17 Pro');
    expect(iphonePpiTable['iPhone18,2']?.name, 'iPhone 17 Pro Max');
    expect(iphonePpiTable['iPhone18,3']?.name, 'iPhone 17');
    expect(iphonePpiTable['iPhone18,4']?.name, 'iPhone Air');
    expect(iphonePpiTable['iPhone14,6']?.name, 'iPhone SE (第 3 代)');
    expect(iphonePpiTable.length, greaterThanOrEqualTo(25));
    expect(iphonePpiTable['iPhone99,9'], isNull);
  });
}
