# ADC Frames MATLAB 双通道录波解析工具

## MATLAB R2017a 和 R2017b

[下载 read_adc_frames_2017.m](https://raw.githubusercontent.com/TheNightElectron/tools/main/adc-frames-matlab/read_adc_frames_2017.m)。只需这一个文件。建议将它保存到英文路径，保留原文件名和 `.m` 扩展名。将 MATLAB 当前文件夹切换到脚本目录，执行

```matlab
setenv('FMCW_DAT', '')
read_adc_frames_2017
```

选择 DAT 文件，确保同名 CSV 放在旁边。也可在编辑器中按 F5 运行整个文件。脚本末尾包含局部函数，请勿只选中前半段执行。使用默认 JVM，建议使用 64 位 MATLAB。

要读前四帧，先在 `read_adc_frames_2017.m` 顶部设置 `firstFrame = 1;` 和 `numFrames = 4;`，保存后运行

```matlab
setenv('FMCW_DAT', 'G:\data\capture_001.dat')
read_adc_frames_2017
disp(selectedFrames)
```

请替换为自己的路径。下文示例中的 `read_adc_frames` 均换成 `read_adc_frames_2017`，其余变量和索引方法相同。2017 版使用英文图题和提示、`subplot` 和基础 CSV 读取选项。关闭图窗预览可将 `showPlots` 设为 `false` 并指定文件路径。下文的 `-batch` 用法仅针对新版。

已在 R2024a 使用千帧录波读取首帧，并核对第 997～1000 帧。兼容版与原版的双路样本及所选帧表一致，四幅子图生成通过。尚未在 R2017a 或 R2017b 环境运行。

## MATLAB R2024a

[下载 read_adc_frames.m](https://raw.githubusercontent.com/TheNightElectron/tools/main/adc-frames-matlab/read_adc_frames.m) 即可使用。脚本读取 ADC_FRAMES 采集程序导出的原始波形和帧索引，按采集顺序拆分为两路 `int16` 列向量，保留全部原始码值。

## 读取第一帧

使用 MATLAB R2024a 和默认 JVM。将一次采集生成的两个文件放在同一目录，保留相同主文件名。例如

```text
G:\数据\capture_001.dat
G:\数据\capture_001.csv
```

1. 把 MATLAB 当前文件夹切换到脚本所在的 `adc-frames-matlab` 目录。
2. 在命令窗口执行下面两行，弹窗中选择 `capture_001.dat`。脚本会自动查找配套的 CSV。

```matlab
setenv('FMCW_DAT', '')
read_adc_frames
```

默认读取第 1 帧，显示两路波形的前 1024 点和首帧单边频谱。频谱取帧首最多 65536 点，长度向下取 2 的整数次幂，去均值并加 Hann 窗，横轴为 MHz，纵轴为 dBFS。工作区内的原始数据不受绘图处理影响。

| 工作区变量 | 内容 |
| --- | --- |
| `adc_m00` | 辅助路原始采样 |
| `adc_m02` | 测量路原始采样 |
| `Fs` | 单通道采样率，默认 2 GHz |
| `frameIndex` | 全文件帧表，包括每路点数、帧时长和起始时间 |
| `selectedFrames` | 本次选择的帧，以及每帧在返回向量中的起止下标 |

## 连续读取四帧

例如读取第 101～104 帧。先在脚本顶部的“用户设置”中修改这两个赋值并保存。文件需至少有 104 帧。若只采集了四帧，把起始帧设为 1。

```matlab
firstFrame = 101;
numFrames = 4;
```

在命令窗口指定实际文件路径并运行。直接在命令窗口给 `firstFrame` 赋值会被脚本顶部的设置覆盖。

```matlab
setenv('FMCW_DAT', 'G:\数据\capture_001.dat')
read_adc_frames
disp(selectedFrames(:, {'frame','level','samples_per_ch','first_idx','last_idx'}))
```

以下代码从拼接后的向量提取所选帧中的第二帧，即本例的原始第 102 帧。帧长允许变化，按索引切分可避免跨帧错位。

```matlab
k = 2;
idx = selectedFrames.first_idx(k):selectedFrames.last_idx(k);
x0 = adc_m00(idx);
x2 = adc_m02(idx);
t = (0:numel(x0)-1)' / Fs;
n = min(1024, numel(x0));
figure
plot(t(1:n)*1e9, x0(1:n), t(1:n)*1e9, x2(1:n))
xlabel('帧内时间 (ns)')
ylabel('ADC 原始码值')
legend('m00 辅助路', 'm02 测量路')
grid on
save('selected_frame.mat', 'x0', 'x2', 'Fs')
```

## 校验整份录波

默认检查整张索引表和 DAT 总字节数，只对所选帧做 CRC32 校验。要检查全部帧但只保留一帧，先将脚本中的 `firstFrame` 和 `numFrames` 都改回 1，再运行

```matlab
setenv('FMCW_DAT', 'G:\数据\capture_001.dat')
setenv('FMCW_CRC_ALL', '1')
read_adc_frames
setenv('FMCW_CRC_ALL', '')
setenv('FMCW_DAT', '')
```

批处理时请预先设置 `FMCW_DAT` 为绝对路径。脚本在 `matlab -batch` 下自动关闭绘图和文件选择框。不要使用 `-nojvm`。

## 文件格式和排错

- 每拍 32 字节，小端有符号 16 位。每拍先存 m00 的 8 点，再存 m02 的 8 点。250 MHz × 8 对应每路 2 GSa/s。每通道相邻采样点间隔为 0.5 ns。
- 相邻两个 F13 边沿之间为一帧。帧号与 MATLAB 下标从 1 开始，CSV 的 `offset_bytes` 从 0 开始。0.5 ms 的一帧每路约 100 万点，双通道共 4 MB。1000 帧约 4 GB，建议按需分段读取。
- CSV 必须是同次录波的帧索引。脚本使用 `frame`、`frames`、`ticket`、`edge_seq`、`level`、`start_tick`、`end_tick`、`offset_bytes`、`size_bytes`、`expected_low_ticks`、`expected_high_ticks`、`tolerance_ppm` 和 `crc32`。上位机趋势 CSV 不适用。
- 若提示字节数或 CRC32 不符，先检查 DAT 是否传输完整、CSV 是否配对。若只想调整时域预览，在脚本中修改 `plotStart` 和 `plotLength`，两者均以采样点为单位。
