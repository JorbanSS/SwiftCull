# SwiftCull 第三方组件说明

SwiftCull 自有代码使用 MIT 许可，见项目根目录 LICENSE。随附组件保留各自的版权和条款。

## ExifTool 13.68

Copyright 2003–2026, Phil Harvey

SwiftCull 通过 macOS 自带的 Perl 在本地运行 ExifTool 命令行工具，读取相机、镜头、拍摄日期、星级和位置，并在用户操作时写入星级与位置。发行包包含未修改的 exiftool、lib 及 README。上游按 Perl 相同条款提供，SwiftCull 选用 Perl Artistic License 分发该组件。

- 主页 https://exiftool.org/
- 上游源码 https://cpan.metacpan.org/authors/id/E/EX/EXIFTOOL/Image-ExifTool-13.68.tar.gz
- 安装包内的说明及许可全文位于 Contents/Resources/ExifTool/README 和 Contents/Resources/ExifTool/Artistic.txt。模块中的其他版权声明随源码保留。
- 构建脚本 Scripts/prepare.sh 验证源码包的 SHA-256。

## 系统组件

SwiftUI、AppKit、Core Image、Core Graphics、Image I/O、MapKit、CryptoKit 等由 macOS 提供。SwiftCull 直接调用系统接口，不随包分发这些框架。压缩功能没有引入其他第三方编解码器。
