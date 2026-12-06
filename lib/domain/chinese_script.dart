import 'package:pinyin/pinyin.dart' show ChineseHelper;

/// [text] in simplified Chinese. Release titles repeat the same blocks
/// (`[1080p]`, `[简繁内封]`) and the conversion is slow on long text, so
/// results are kept.
String simplifiedChinese(String text) {
  if (!_hasCjk(text)) return text;
  if (_simplified.remove(text) case final value?) {
    return _simplified[text] = value;
  }
  if (_simplified.length >= _maxSimplifiedEntries) {
    _simplified.remove(_simplified.keys.first);
  }
  return _simplified[text] = ChineseHelper.convertToSimplifiedChinese(
    _replace(text, _simplifiedForms),
  );
}

const _maxSimplifiedEntries = 4096;
final _simplified = <String, String>{};

/// [text] in simplified Chinese character by character, without
/// [simplifiedChinese]'s phrase conversion, which costs several times more
/// for the rare word it changes; [text] itself when nothing changes.
String simplifiedCharacters(String text) {
  if (!_hasCjk(text)) return text;
  final buffer = StringBuffer();
  var changed = false;
  for (final rune in text.runes) {
    if (rune < _cjkStart) {
      buffer.writeCharCode(rune);
      continue;
    }
    final char = String.fromCharCode(rune);
    final simplified = ChineseHelper.convertCharToSimplifiedChinese(char);
    if (simplified != char) changed = true;
    buffer.write(simplified);
  }
  return changed ? buffer.toString() : text;
}

const _cjkStart = 0x2E80;

bool _hasCjk(String text) {
  for (var i = 0; i < text.length; i++) {
    if (text.codeUnitAt(i) >= _cjkStart) return true;
  }
  return false;
}

/// [text] in traditional Chinese as Taiwan writes it, for searches that
/// match character for character, such as Bahamut's.
String taiwanChinese(String text) => _hasCjk(text)
    ? _replace(ChineseHelper.convertToTraditionalChinese(text), _taiwanForms)
    : text;

String _replace(String text, Map<int, int> forms) {
  var changed = false;
  for (final rune in text.runes) {
    if (forms.containsKey(rune)) {
      changed = true;
      break;
    }
  }
  if (!changed) return text;
  return String.fromCharCodes(text.runes.map((rune) => forms[rune] ?? rune));
}

Map<int, int> _forms(String from, String to) {
  final keys = from.runes.toList();
  final values = to.runes.toList();
  assert(keys.length == values.length, 'Unpaired forms');
  return {for (var i = 0; i < keys.length; i++) keys[i]: values[i]};
}

// The pinyin package's tables write some characters in older or Japanese
// forms (爲, 録, 説), leave others out (弒) and turn a few traditional ones
// into rare ones. These pairs, taken from OpenCC's STCharacters,
// TSCharacters and TWVariants, set them right.

/// The package's traditional result → the Taiwan form.
final Map<int, int> _taiwanForms = _forms(
  '丢爲麽産衆伫刹厠啓咤谘姹屭幂弑録抛昵榝牦疴癡瘺堿糍緼縆綫絶緑肴齶苎蒀蒏藴蘖虱説謡'
      '輼醖鈎銹鋭雇鞲顔駡鮎鯵鼇鷄僞喫嫺嬀峯幺擡棱檐泄潙潨牀痹皁着睾祕竈糉繮纔羣脣蔘蔿裏'
      '覈踊鉢鍼麪',
  '丟為麼產眾佇剎廁啟吒諮奼屓冪弒錄拋暱樧犛痾痴瘻鹼餈縕緪線絕綠餚顎苧蒕醟蘊櫱蝨說謠'
      '轀醞鉤鏽銳僱韝顏罵鯰鰺鰲雞偽吃嫻媯峰么抬稜簷洩溈潀床痺皂著睪秘灶粽韁才群唇參蒍裡'
      '核踴缽針麵',
);

/// Traditional characters the package misses or misreads → simplified,
/// replaced before it converts.
final Map<int, int> _simplifiedForms = _forms(
  '乾佇佈佔侷俬倖僱兇冑剋剷卹卽厤吒唸喫噁噹嚐嚥嚮囌塚墰壎壜奬嬀孃寀峯崑崙嵗巖廕弒弔'
      '彔彫彿徵悽慤慼慾懞拋挱捱擣敎旂旣昇朮枴柺査棊榘榦槓樑檯欅殭殻氾汎泝洩溼滙滷潀潙濛'
      '瀰燬燻牀獃琱甦甯畵痠痺癒皁盃眞睪矇碕祕稜穭竪箇簑籤糉糰絃綉綑綳綵縴纔罎羣羶翫脣脩'
      '舘菴菸著蒐蒕蓆蔘薹蝨裏襉襬覈託諮譁譟譭賫贜踰蹟週遡醟醣釦鉅鉳錼鍅鍊鍼鎌鎚鎭鑑钁閤'
      '闇陞霑靦韆韝顎飱餈餘餬餵鬨鯰鳬鵰鹼麫麴',
  '干伫布占局私幸雇凶胄克铲恤即历咤念吃恶当尝咽向苏冢坛埙坛奖妫娘采峰昆仑岁岩荫弑吊'
      '录雕佛征凄悫戚欲蒙抛挲挨捣教旗既升术拐拐查棋矩干杠梁台榉僵壳泛泛溯泄湿汇卤潨沩蒙'
      '弥毁熏床呆雕苏宁画酸痹愈皂杯真睾蒙埼秘棱穞竖个蓑签粽团弦绣捆绷彩纤才坛群膻玩唇修'
      '馆庵烟着搜蒀席参苔虱里裥摆核托咨哗噪毁赍赃逾迹周溯蒏糖扣巨锫镎钫炼针镰锤镇鉴镢合'
      '暗升沾腼千鞲腭飧糍余糊喂哄鲇凫雕碱面曲',
);
