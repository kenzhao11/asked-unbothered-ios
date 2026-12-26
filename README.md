# 被问到不慌 · iOS 技术样品

留学生听课 App 的「被问到不慌」技术样品（真机 60 分钟稳定性 + 延迟测试用）。

## 功能
- 麦克风 16 kHz 实时采集
- 本地流式英文转写：sherpa-onnx + Kroko streaming zipformer (2025-08-06) + 英文在线标点
- 本地说话人分离：pyannote segmentation 3.0 (int8) + ERes2Net 英文声纹；10 秒本人声纹登记
- 保留最近 60 秒英文转写（带时间、说话人），后台逐句翻译成中文
- 点击（或每 5 分钟自动点击）：从最近 30 秒、排除本人，挑最近的提问（最多 3 个候选），调用 WorkBuddy Hy4.1 Flash 流式生成 2 句英文回答（≤15 词）+ 中文意思
- 遥测：每 5 秒记录电量、ProcessInfo.thermalState、句数、内存，可导出 JSON

## 打包
GitHub Actions 手动触发 `iOS Package (unsigned IPA)`，产物为未签名 IPA，用 Sideloadly 安装到 iPhone。

## 设置
App 内「设置」里填写 WorkBuddy Access Token / uid（只存本机 UserDefaults，不进仓库）。
