/// iPhone 型号标识（`utsname.machine`，如 `iPhone17,2`）→ 机型名与 Apple 标称 PPI。
///
/// 标识来源：libimobiledevice 设备库 / Lirum Labs 标识表（2025–2026 年机型已核对：
/// iPhone18,1 = 17 Pro、iPhone18,2 = 17 Pro Max、iPhone18,3 = 17、iPhone18,4 = Air、
/// iPhone18,5 = 17e；iPhone17,5 = 16e）。
/// PPI 来源：Apple 各机型技术规格页（标称值；与实测像素算出的值差 <0.5%，可忽略）。
class IphoneModel {
  const IphoneModel(this.name, this.ppi);
  final String name;
  final double ppi;
}

const Map<String, IphoneModel> iphonePpiTable = {
  // iPhone SE（第 2 / 3 代）
  'iPhone12,8': IphoneModel('iPhone SE (第 2 代)', 326),
  'iPhone14,6': IphoneModel('iPhone SE (第 3 代)', 326),
  // iPhone 12
  'iPhone13,1': IphoneModel('iPhone 12 mini', 476),
  'iPhone13,2': IphoneModel('iPhone 12', 460),
  'iPhone13,3': IphoneModel('iPhone 12 Pro', 460),
  'iPhone13,4': IphoneModel('iPhone 12 Pro Max', 458),
  // iPhone 13
  'iPhone14,4': IphoneModel('iPhone 13 mini', 476),
  'iPhone14,5': IphoneModel('iPhone 13', 460),
  'iPhone14,2': IphoneModel('iPhone 13 Pro', 460),
  'iPhone14,3': IphoneModel('iPhone 13 Pro Max', 458),
  // iPhone 14
  'iPhone14,7': IphoneModel('iPhone 14', 460),
  'iPhone14,8': IphoneModel('iPhone 14 Plus', 458),
  'iPhone15,2': IphoneModel('iPhone 14 Pro', 460),
  'iPhone15,3': IphoneModel('iPhone 14 Pro Max', 460),
  // iPhone 15
  'iPhone15,4': IphoneModel('iPhone 15', 460),
  'iPhone15,5': IphoneModel('iPhone 15 Plus', 460),
  'iPhone16,1': IphoneModel('iPhone 15 Pro', 460),
  'iPhone16,2': IphoneModel('iPhone 15 Pro Max', 460),
  // iPhone 16
  'iPhone17,3': IphoneModel('iPhone 16', 460),
  'iPhone17,4': IphoneModel('iPhone 16 Plus', 460),
  'iPhone17,1': IphoneModel('iPhone 16 Pro', 460),
  'iPhone17,2': IphoneModel('iPhone 16 Pro Max', 460),
  'iPhone17,5': IphoneModel('iPhone 16e', 460),
  // iPhone 17
  'iPhone18,3': IphoneModel('iPhone 17', 460),
  'iPhone18,4': IphoneModel('iPhone Air', 460),
  'iPhone18,1': IphoneModel('iPhone 17 Pro', 460),
  'iPhone18,2': IphoneModel('iPhone 17 Pro Max', 460),
  'iPhone18,5': IphoneModel('iPhone 17e', 460),
};
