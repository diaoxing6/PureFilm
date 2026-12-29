# 11 款 sRGB 色表的来源和复测

源项目为 Aaron Buchler（abpy）的 [FujifilmCameraProfiles](https://github.com/abpy/FujifilmCameraProfiles/tree/b5a1f16abfb2759b337c83d69d9dc49470e7e518/cube%20lut)。此目录的 `Source` 保留了 11 份原始 `*_sRGB.cube`，对应版本与每份文件的 Git 对象编号见 [source.json](source.json)。色表和适配版本均按 [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/) 提供。再分发色表时请保留署名、来源、许可、修改说明，限非商业用途，改编的色表沿用相同许可。作者说明[照片归拍摄者](https://github.com/abpy/FujifilmCameraProfiles#licensing)。

## 适配方法

- `prepare.py` 转换仓库中的直接 sRGB 表。每卷保留 32 × 32 × 32 个 RGB 节点，红通道变化最快。加上不透明的 Alpha 通道后用小端 RGBA Float32 储存。每份 512 KiB，11 份共 5.5 MiB。原始文本和测试代码不进入 App。
- [上游输入说明](https://github.com/abpy/FujifilmCameraProfiles#usage)要求使用线性反差的图像。手机已做过影调处理。为减轻叠加反差，`FilmStock.swift` 取 Provia 中性灰阶的亮度曲线，用其 90% 与 10% 恒等映射混合，固定两端后求分段线性逆映射，生成 1024 点的输入曲线，三通道相同。这是对手机 SDR 输入的近似补偿，无法恢复 RAW 信息。
- `FilmEngine.swift` 在同一 sRGB 工作空间先补偿输入，再套用所选的单张色表。Classic Neg、Nostalgic Neg、Bleach Bypass 均使用直接表，跳过仓库另附的 Provia 转换表。之后各卷都保留轻柔光、颗粒和暗角。
- 预览和照片共用渲染函数，照片单独由相机静态输出生成。加载时若某个文件缺失或大小异常，App 会提示并隐藏相应名称。若无法建立输入曲线，快门将停用并提示重新安装完整版本。

## 本机复测

从 Xcode 工程所在的 PureFilm 目录运行以下命令。只需在开发或更新色表时执行，iPhone 无需安装 Python 或下载任何东西。

```sh
python3 Profiles/prepare.py --check
test_dir="$(mktemp -d)"
cp PureFilm/Profiles/*.pflut "$test_dir/"
swiftc -O PureFilm/FilmStock.swift PureFilm/FilmEffects.swift PureFilm/PhotoAspect.swift PureFilm/FilmEngine.swift Profiles/Tests/main.swift -o "$test_dir/check"
"$test_dir/check"
swiftc -O PureFilm/FilmStock.swift PureFilm/FilmEffects.swift PureFilm/PhotoAspect.swift PureFilm/FilmEngine.swift Tests/Aspect/main.swift -o "$test_dir/aspects"
"$test_dir/aspects"
swiftc -O PureFilm/FilmStock.swift PureFilm/FilmEffects.swift PureFilm/PhotoAspect.swift PureFilm/FilmEngine.swift Tests/Effects/main.swift -o "$test_dir/effects"
"$test_dir/effects" --48mp
swiftc PureFilm/ZoomStop.swift Tests/Zoom/main.swift -o "$test_dir/zoom"
"$test_dir/zoom"
swiftc PureFilm/PhotoAspect.swift PureFilm/FocusTransform.swift Tests/Focus/main.swift -o "$test_dir/focus"
"$test_dir/focus"
```

第一条命令验证源文件、节点数、数值范围和 App 资源。移除 `--check` 可从已核验的源文件重新生成资源。其余命令用 Mac 的 Metal 运行离线合成色卡，比较 11 款胶卷的 55 种配对、36 个色块的预览和 JPEG、约 1200 万像素的横竖输出及色彩标记。真实相机的白平衡、曝光和方向感应需另行实拍。
