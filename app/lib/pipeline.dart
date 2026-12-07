// 拾声 v4 · 渲染管线版本：索引与摘要都靠它判断音频是否过期。
// dsp-v7-split：句级拆分 + 句间停顿调参 + 每块 flush，旧音频需重排。
const String audioPipelineVersion = 'dsp-v7-split';
