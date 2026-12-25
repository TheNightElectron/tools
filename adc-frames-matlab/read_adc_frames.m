%% ADC_FRAMES 双通道原始数据解析。MATLAB R2024a，直接运行本脚本。
% DAT 与同名 CSV 放在一起。所有帧号、样本序号均从 1 开始，CSV 字节偏移从 0 开始。
% 设备以 250 MHz 接收两路数据，每拍每路 8 点，按 m00 的 8 点、m02 的 8 点依次保存。
% PL 的 512 KiB FIFO 只吸收 DDR 等待，完整采集保存在 PL 外接 4 GiB DDR4。
% 采完后 PS 分块导出 DAT。CSV 记录每帧在 DAT 中的位置，帧长可以变化。

%% 用户设置
% 桌面模式默认弹出文件选择框，批处理请设置 FMCW_DAT 为 DAT 文件的完整路径。
dataFile = getenv('FMCW_DAT');
firstFrame = 1;          % 起始帧，例如 500
numFrames = 1;           % 从起始帧读几帧，按时间顺序拼接。1000 帧的两路 int16 约占 4 GB。
checkAllCRC = strcmp(getenv('FMCW_CRC_ALL'),'1');     % false 校验选中帧，true 校验整份 DAT，仍只保留选中的帧
showPlots = usejava('desktop') && ~batchStartupOptionUsed;        % 显示首个选中帧两路波形及频谱
plotStart = 1;           % 波形在首个选中帧中的起始点
plotLength = 1024;       % 只改变显示范围，保留全部原始采样点

%% 运行后在工作区中读取 adc_m00、adc_m02、selectedFrames 和 frameIndex
% 两路均为 int16 列向量，无移位、滤波或降采样。Fs 为每通道采样率。
% 提取选中数据中的第 k 帧，例如
% k = 1; idx = selectedFrames.first_idx(k):selectedFrames.last_idx(k);
% x0 = adc_m00(idx); x2 = adc_m02(idx); t = (0:numel(x0)-1)'/Fs;
Fs = 2e9;
if ~isfile(dataFile)
    assert(showPlots && isempty(getenv('FMCW_DAT')), '请设置 FMCW_DAT 指向外部录波文件 %s',dataFile);
    [fileName, folder] = uigetfile('*.dat','选择 ADC 采集文件');
    if isequal(fileName,0), error('未选择 DAT 文件。'); end
    dataFile = fullfile(folder,fileName);
end
clear adc_m00 adc_m02 frameIndex selectedFrames
[adc_m00,adc_m02,frameIndex,selectedFrames] = loadCapture( ...
    dataFile,firstFrame,numFrames,checkAllCRC,Fs);
if showPlots
    plotCapture(adc_m00,adc_m02,selectedFrames(1,:),Fs,plotStart,plotLength);
end

function [m00,m02,T,S] = loadCapture(path,first,n,allCRC,fs)
    [folder,base] = fileparts(path);
    indexFile = fullfile(folder,[base '.csv']);
    assert(isfile(indexFile),'找不到同名帧索引文件 %s',indexFile);
    T = readtable(indexFile,'Delimiter',',','VariableNamingRule','preserve');
    keys = {'frame','frames','ticket','edge_seq','level','start_tick','end_tick', ...
            'offset_bytes','size_bytes','expected_low_ticks','expected_high_ticks', ...
            'tolerance_ppm','crc32'};
    assert(all(ismember(keys,T.Properties.VariableNames)),'CSV 缺少 ADC_FRAMES 索引字段。');
    N = height(T);
    assert(N>=1 && N<=1024,'CSV 帧数超出范围。');
    values = T{:,keys};
    assert(isnumeric(values) && all(isfinite(values(:)) & values(:)>=0 & ...
        values(:)==fix(values(:)) & values(:)<2^32),'CSV 中有无效数值。');
    assert(isequal(T.frame,(1:N)') && all(T.frames==N & T.ticket==T.ticket(1)), ...
        'CSV 的帧号、总帧数或采集任务号不一致。');
    assert(all(ismember(T.level,[0 1])) && all(abs(diff(T.level))==1) && ...
        all(mod(diff(T.edge_seq),2^32)==1) && all(T.start_tick(2:end)==T.end_tick(1:end-1)), ...
        '帧不连续，请检查 F13 边沿序号、电平和时间戳。');
    ticks = mod(T.end_tick-T.start_tick,2^32);  % 允许 32 位计数器回绕
    nominal = T.expected_low_ticks;
    nominal(T.level==1) = T.expected_high_ticks(T.level==1);
    tol = max(2,ceil(nominal.*T.tolerance_ppm/1e6));
    assert(all(ticks>=250 & ticks<=2500000 & T.tolerance_ppm<=100000 & ...
        abs(ticks-nominal)<=tol),'帧时长不在采集时规定的容差内。');
    assert(all(T.size_bytes==ticks*32) && ...
        isequal(T.offset_bytes,[0;cumsum(T.size_bytes(1:end-1))]), ...
        'CSV 中的字节数或帧偏移不连续。');
    info = dir(path);
    assert(info.bytes==sum(T.size_bytes) && info.bytes<=2^32, ...
        'DAT 实际字节数和 CSV 不一致，文件可能未传输完整。');
    T.samples_per_ch = T.size_bytes/4;  % 2 通道 × 2 字节
    T.duration_us = T.samples_per_ch/fs*1e6;
    T.start_s = T.offset_bytes/(4*fs);
    validateattributes(first,{'numeric'},{'scalar','integer','>=',1,'<=',N});
    validateattributes(n,{'numeric'},{'scalar','integer','>=',1,'<=',N-first+1});
    last = first+n-1;
    S = T(first:last,:);
    S.last_idx = cumsum(S.samples_per_ch);
    S.first_idx = S.last_idx-S.samples_per_ch+1;
    fprintf('文件共 %d 帧，每路 %.0f 点，时长 %.6f ms，DAT 共 %.0f 字节。\n', ...
        N,sum(T.samples_per_ch),sum(T.duration_us)/1000,info.bytes);

    [fid,msg] = fopen(path,'rb');
    assert(fid>=0,'无法打开 DAT 文件，%s',msg);
    closeFile = onCleanup(@() fclose(fid)); %#ok<NASGU>
    assert(usejava('jvm'),'CRC32 校验需要 MATLAB 默认的 JVM，请勿使用 -nojvm。');
    crc = java.util.zip.CRC32();
    [~,~,endian] = computer;
    m00 = zeros(S.last_idx(end),1,'int16');
    m02 = zeros(size(m00),'int16');
    if allCRC, rows = 1:N; else, rows = first:last; end
    assert(fseek(fid,T.offset_bytes(rows(1)),'bof')==0,'无法定位起始帧。');
    for i = rows
        [raw,count] = fread(fid,T.size_bytes(i),'*uint8');
        assert(count==T.size_bytes(i),'第 %d 帧数据不足。',i);
        crc.reset();
        crc.update(typecast(raw,'int8'));
        assert(double(crc.getValue())==T.crc32(i),'第 %d 帧 CRC32 校验失败。',i);
        if i>=first && i<=last
            % 每列对应一拍。MATLAB 按列展开，先取各列的前 8 行或后 8 行。
            words = reshape(typecast(raw,'int16'),16,[]);
            if endian=='B', words = swapbytes(words); end
            k = i-first+1;
            a = S.first_idx(k); b = S.last_idx(k);
            m00(a:b) = reshape(words(1:8,:),[],1);
            m02(a:b) = reshape(words(9:16,:),[],1);
        end
        if allCRC && mod(i,100)==0, fprintf('已检查 %d/%d 帧。\n',i,N); end
    end
    fprintf('索引连续，CRC32 通过 %d 帧，已读第 %d 至 %d 帧，每路 %.0f 点。\n', ...
        numel(rows),first,last,numel(m00));
    disp(S(1:min(5,n),{'frame','edge_seq','level','duration_us','samples_per_ch','first_idx','last_idx'}));
end

function plotCapture(m00,m02,entry,fs,start,span)
    L = entry.samples_per_ch;
    validateattributes(start,{'numeric'},{'integer','scalar','>=',1,'<=',L});
    validateattributes(span,{'numeric'},{'integer','scalar','positive'});
    idx = start:min(start+span-1,L);
    % 频谱只用于预览，取本帧开头最多 65536 点，去均值后加 Hann 窗。
    M = 2^floor(log2(min(65536,L)));
    win = 0.5-0.5*cos(2*pi*(0:M-1)'/M);
    freq = (0:M/2)'*fs/M/1e6;
    channels = {m00,m02};
    names = {'m00','m02'};
    colors = [0.02 0.35 0.68; 0.78 0.29 0.06];
    levels = {'低电平','高电平'};
    figure('Name','ADC 原始数据','NumberTitle','off','Color','w','Position',[80 80 1280 690]);
    tiles = tiledlayout(2,2,'TileSpacing','compact','Padding','compact');
    title(tiles,sprintf('第 %d 帧    |    F13 %s    |    每路 %d 点    |    %.3f µs', ...
        entry.frame,levels{entry.level+1},L,entry.duration_us),'FontSize',15);
    for k = 1:2
        x = channels{k};
        nexttile
        plot((idx-1)*1e9/fs,x(idx),'Color',colors(k,:),'LineWidth',1);
        grid on; axis tight
        xlabel('帧内时间 (ns)'); ylabel('原始码值 (int16)');
        title(sprintf('%s   时域   第 %d 至 %d 点',names{k},idx(1),idx(end)));
        sig = double(x(1:M));
        mag = abs(fft((sig-mean(sig)).*win))/sum(win);
        mag = mag(1:M/2+1);
        mag(2:end-1) = 2*mag(2:end-1);
        nexttile
        plot(freq,20*log10(max(mag/32768,1e-8)),'Color',colors(k,:));
        grid on; axis tight; xlim([0 fs/2e6]);
        xlabel('频率 (MHz)'); ylabel('幅值 (dBFS)');
        title(sprintf('%s   单边频谱   帧首 %d 点',names{k},M));
    end
end
