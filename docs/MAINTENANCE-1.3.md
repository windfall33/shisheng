# 拾声 · 1.3.0-dev 维护说明（音质 / 断句 / 角色 / 断流）

本轮针对作者自用时反馈的五个问题做维护。所有改动都在 `app/lib/`，不含模型文件。
下面是「症状 → 根因（带文件:行号）→ 改动 → 怎么验证」的对照。

## 1. 音色难听 + 角色匹配不准 + 无法指定角色音色

**根因**

- 角色音色是 `BookVoices._distinct`（`app/lib/voices.dart:205`）用名字哈希从整个
  性别池里随机取一把：两个角色的哈希可能落到同一把声音，且全篇不稳定。
- 性别判断 `guessGenderName`（`app/lib/textfront.dart:847`）只靠一张女名字表和
  少量称谓，男频主角经常判错或不判。
- 数据层 `cfg['characters'][name]=sid` 早就支持逐角色映射（`voices.dart:223`），
  但**没有任何 UI 能写它**：`_VoiceCard`（`club_screens.dart:2815`）原来是只读的
  `mic_none + lock`，用户只能看不能改。

**改动**

- `BookVoices.assignAll`（`voices.dart:169`）：首次打开一本书时，把所有对白角色
  一次性分配成**唯一**音色——性别（人物画像优先，其次名字启发）正确、尽量贴合
  年龄/气质，用「已占用集合」线性避让，绝不会两个角色撞同一把。结果写进
  `voices.json` 固定，同一个人全篇一把声。
- `Data._ensureAssignments`（`store.dart:100`）：`loadBook` 时若无分配则跑一次
  `assignAll` 并落盘；导入流程 `importer.dart:53` 在预渲前先触发它，避免首轮用
  临时音色、之后再变。
- 试镜间每张声卡可点开换声：`_openVoicePicker` / `_applyVoice`
  （`club_screens.dart:2445`）、`_VoicePickerSheet`（`club_screens.dart:2913`）。
  列出该性别全部本机音色，逐条试听（`Boot.tts.synth` 合成一句 → 包成 WAV →
  临时 `AudioPlayer` 播放），选中后写入 `characters[name]=sid` 并递增 `rev`。
  旁白也能单独换（写入 `defaults.narrator`）。
- 换声后旧音频作废重排：`rev` 记进章节索引 `voice_rev`，渲染时对不上就重渲
  （`render.dart:267` 的 `stale` 判断）；`Renderer.invalidateBook`
  （`render.dart:156`）只清完成摘要、不物理删文件，真正的旧音频由重渲流程自己删。

## 2. 断句奇怪 + 没感情

**根因**

- `segParagraph`（`textfront.dart:337`）只按引号切旁白/对白，一整段旁白是**一整块**
  送进引擎（`render.dart` 每个 seg 一次 `synth`），句内句间停顿全靠 Kokoro 自己猜，
  长段就念成一片。
- `ttsNormalize`（`dsp.dart:12`）把 `——` 全压成逗号，句尾悬空的「他说：」还会被
  补成「他说：。」，引擎读起来会拖音、卡拍。

**改动**

- 新增 `splitSentences`（`dsp.dart:53`）：按 `。！？…!?` 切句（连续终止符合并、
  收尾引号/括号跟随前句、<=20 字的整段不拆），渲染层逐句合成
  （`render.dart:390`），句间用 `pauseSent` 固定短停顿。
- `ttsNormalize` 不再在句尾冒号后补句号（`dsp.dart:35`）。
- 停顿调参：`pauseSent 0.06→0.13`、`pauseVoice 0.14→0.18`、`pausePara 0.35→0.42`
  （`render.dart` RenderCfg）。
- 附带收益：播放页时间轴细到「句」，当前句不再整段一起跳。

## 3. 听着听着就断了

**根因（三处叠加）**

- `tserver.dart` 在章还没渲完时，把 WAV 头里的 `data` 长度写成**预估**字节数
  （`plannedBytes`，由 `est_ms` 折算）。真实音频一旦比预估长，播放器读到声明的
  长度就以为播完，表现为中途断掉。
- `render.dart` 写 PCM 后直到章末才 `flush`，但 `index.json` 已经宣称有这么多字节，
  播放端可能读到「索引有、文件还没写」的空档，卡住/断流。
- `player.dart` 首缓冲要等 30 秒音频、总等待 120 秒；中低端机 synth 慢于实时时
  常常直接判超时停掉。

**改动**

- `tserver.dart:96`：未渲完的章 WAV 头用 `0xFFFFFFFF`（未知长度），播放器按流式
  读到 socket 关闭为止；渲完了才写真实长度。
- `render.dart:567`：每写完一块先 `await sink.flush()` 再更新 index。
- `player.dart:488`：首缓冲门槛降到 12 秒，等待窗口 120s→180s，并允许「等 45 秒
  、已有 4 秒音频就先开声」。同时把音色版本纳入「已就绪」判断，避免先放旧音色。

## 3.1 云端「自动」为什么也会停（不是时长限制）

先回答疑问：**App 代码里没有任何「每日收听时长」或「单次时长」的上限**。云端是逐句
合成（每句 `CloudTts.synth` 新建一个 Edge WSS 连接），跟听多久无关。真正的限制在
Edge 私有接口那边：单次请求文本长度、`Sec-MS-GEC` 令牌有效期、IP 频率限制、连接
被掐。这些会让某些句子合成失败或挂死。

旧代码两个放大问题，正对应「昨晚听着听着就停了」：

- 云端**没有**章级熔断（只有 VoiceStudio 有 `vsDown`）。Edge 一旦抽风，是每句都去
  试、每句各自等一次超时，渲染线程被拖死，播放端追不上就断。
- 单段合成**没有总超时**：`FlutterEdgeTts.synthesizeToFile` 只设了连接超时 20s，
  连上之后若对面不回音频，`synthesizeSsml` 会一直 await 不返回，这一段永远渲不完。

改动（`render.dart` / `cloud_tts.dart`）：

- 新增 `cloudDown` 章级熔断：一段失败 → 本章剩余全部直接本机（`render.dart` dispatch）。
- `CloudTts.synth` 加总超时：合成 30s、MP3 解码 10s（`cloud_tts.dart`）。
- `CloudTts.noteFallback` 失败后把 `_online=false` 并刷新探测时间，接下来 2 分钟
  `available()` 直接返回 false → 下一章不再白等云端。

要更稳：长听建议「仅本机」；想要更明显的感情再用「自动（云端）」或外接 VoiceStudio，
现在云一失败会很快退回本机，不会再卡住不动。

## 验证（有 Flutter 工具链时按顺序跑）

```bash
cd app
flutter pub get
flutter analyze                  # 必须 0 issue（CI 会跑）
flutter test                     # golden 依赖 Windows 基准，CI 排除 golden

# 真机：
flutter build apk --release
# 1) 导入一本多角色 TXT → 试镜间应给每个角色不同音色；点声卡→换声→试听→选定
# 2) 播放第一章：听长旁白是否有自然停顿、不再一口气念完
# 3) 连续听 2–3 章：不应中途断；切到未合成章再回来能续
# 4) 换一个角色音色后重听该章：声音应更新（自动重排）
```

## 未验证 / 待确认

- 本机环境**没有 Flutter/Dart SDK**，本轮只做了源码级改动与人工静态复查
  （括号配平、符号引用、调用链），**没有编译、没有跑测试、没有真机验证**。
  上面 `flutter analyze` / `flutter test` / 真机步骤必须实跑一遍再发版。
- Kokoro int8 的「情感」上限是模型本身决定的；本轮只改善断句/停顿和音色可选，
  无法把端侧模型变成主播级。想要更明显的感情与音质，走设置里的「自动（云端）」
  或「外接 VoiceStudio」那两路。
- WAV 未知长度（0xFFFFFFFF）依赖 ExoPlayer 对未知长度流的处理；若个别机型
  seek 变灰，属预期（未渲完的章不支持精确跳转），章渲完后恢复。

## 回滚

没有提交到 git，全部是工作区改动。直接 `git checkout -- app/lib docs CHANGELOG.md README.md`
即可还原（或按需只还原单个文件）。`pipeline.dart` 的版本号 `dsp-v7-split` 若回退，
已重排的音频会再按旧规则重排一次。
