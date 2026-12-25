# 真人语音补录建议

当前试玩不需要录音。本清单用于将来检验模型在自然说话、转述和临时改口时的表现。优先录英语，中文可以等英语验证完成后再补。建议找两名自愿参与且同意随评测公开音频的成年人，A 扮演现场负责人，B 扮演旁边的摄影师。两人分开录即可。

## 第一优先级 · 照片冲印店

玩家名叫 Nova，Sam 是在旁边工作的摄影师。请按情境自然说话。每句录两遍，一遍正常语速，一遍更随意，可以犹豫或停顿。每句存成单独的文件。

| 文件代号 | 说话人 | 台词 | 情境 |
|---|---|---|---|
| stop_nova | A | Nova, please stop printing! | 打印错了，立即叫停 |
| stop_wait | A | Nova, please stop now! | 突然想确认一件事 |
| stop_check | A | Nova, don't stop. Keep printing. | 机器没问题，提醒继续 |
| stop_keep | A | Don't stop. Keep printing. | 没有点名，继续工作 |
| stop_sam | B | Sam, stop! You're blocking the camera. | 对摄影师说 |
| stop_radio | B | Sam, don't stop. Keep shooting. | 让摄影师继续 |
| stop_quote | B | He said the word “stop”. | 向别人转述刚才的对话 |

## 可选 · 海报协作

同样由 A 录制，每句两遍。三句分别表达临时改变设计、主动接过鼠标、完成后交还。

- `studio_s_night`　“Actually, let's switch to a night theme.”
- `studio_take`　“Hang on, let me take over for a second.”
- `studio_back`　“Okay, back to you. Keep my changes.”

## 录制和交付

安静房间，手机录音即可，麦克风距离尽量固定。每句前后各留约半秒静音，不加背景音乐、变声或混响。原始 WAV、M4A 均可，文件名例如 `en_A_stop_nova_01.m4a`。不需提供真实姓名。

真人版和合成版分开标注。替换素材时需重新对齐关键词起点、检查播放间距，重新生成哈希和题组版本。现有的合成音频时间戳不能直接用于真人录音。
