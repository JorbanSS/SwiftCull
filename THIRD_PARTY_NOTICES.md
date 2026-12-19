# SwiftCull 第三方组件说明

SwiftCull 自有代码使用 MIT 许可，见项目根目录 LICENSE。随附组件保留各自的版权和条款。

## ExifTool 13.68

Copyright 2003–2026, Phil Harvey

SwiftCull 通过 macOS 自带的 Perl 在本地运行 ExifTool 命令行工具，读取相机、镜头、拍摄日期、星级和位置，并在用户操作时写入星级与位置。发行包包含未修改的 exiftool、lib 及 README。上游按 Perl 相同条款提供，SwiftCull 选用 Perl Artistic License 分发该组件。

- 主页 https://exiftool.org/
- 上游源码 https://cpan.metacpan.org/authors/id/E/EX/EXIFTOOL/Image-ExifTool-13.68.tar.gz
- 安装包内的说明及许可全文位于 Contents/Resources/ExifTool/README 和 Contents/Resources/ExifTool/Artistic.txt。模块中的其他版权声明随源码保留。
- 构建脚本 Scripts/prepare.sh 验证源码包的 SHA-256。

## SFace Core ML 模型（可选下载，不随包分发）

「人物与宠物」使用 [OpenCV Zoo SFace](https://github.com/opencv/opencv_zoo/tree/main/models/face_recognition_sface) 的 [Core ML 转换包](https://huggingface.co/pallepadehat/recall-sface-coreml)，两者均采用 Apache License 2.0。应用按需下载固定版本 3d444113651907f65d420a5dd5319ba4c5e7623a 的 sface.aar（17,966,331 字节），验证 SHA-256 后在本机编译。安装目录保留模型包中的 [许可文件](https://github.com/opencv/opencv_zoo/blob/main/models/face_recognition_sface/LICENSE)。猫狗检测和外观特征提取使用系统 Vision 框架。

## SigLIP 2 Base Core ML 模型（可选下载，不随包分发）

AI 语义搜索使用按需下载的 SigLIP 2 B/16-256 模型，模型权重不在本仓库或应用安装包内。用户首次在设置中开启 AI 语义搜索时，SwiftCull 从以下 Hugging Face 仓库下载模型转换包，并按 `Sources/SwiftCull/Search/SemanticModel.swift` 中固定的 SHA-256 校验：

- 上游模型：google/siglip2-base-patch16-256（https://huggingface.co/google/siglip2-base-patch16-256），Apache-2.0 许可，Google。
- Core ML 转换：palmier-io/siglip2-base-coreml（https://huggingface.co/palmier-io/siglip2-base-coreml），由 palmier-io 基于 google/siglip2-base-patch16-256 转换并以 Apache-2.0 发布；转换脚本位于 https://github.com/palmier-io/palmier-pro/tree/main/models/siglip2。
- 下载内容包含 ImageEncoder.mlpackage.zip、TextEncoder.mlpackage.zip 和 tokenizer.zip（Gemma SentencePiece 分词器）。模型仅在用户主动开启时下载到 `~/Library/Application Support/SwiftCull/Models/`，照片与搜索文字在本机计算，不会上传。
- 模型卡与许可：https://huggingface.co/palmier-io/siglip2-base-coreml 与 https://huggingface.co/google/siglip2-base-patch16-256。

## 系统组件

SwiftUI、AppKit、Core Image、Core Graphics、Image I/O、MapKit、CryptoKit 等由 macOS 提供。SwiftCull 直接调用系统接口，不随包分发这些框架。压缩功能没有引入其他第三方编解码器。
