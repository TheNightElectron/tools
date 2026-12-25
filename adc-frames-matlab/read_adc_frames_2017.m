%% ADC_FRAMES reader for MATLAB R2017a/R2017b. Run the entire file (F5).
% Choose a DAT in desktop mode or set FMCW_DAT to its absolute path.
% Keep the matching CSV beside it. Indices below start at 1.
dataFile = getenv('FMCW_DAT');
firstFrame = 1;
numFrames = 1;
checkAllCRC = strcmp(getenv('FMCW_CRC_ALL'),'1');
showPlots = usejava('desktop');
plotStart = 1;
plotLength = 1024;
% Each 250 MHz beat contains 8 samples per channel. No filtering or scaling.
Fs = 2e9;
if isempty(dataFile) || exist(dataFile,'file') ~= 2
    assert(showPlots && isempty(getenv('FMCW_DAT')), 'Set FMCW_DAT to an existing DAT file. Got %s',dataFile);
    [fileName, folder] = uigetfile('*.dat','Select ADC capture');
    if isequal(fileName,0), error('No file selected.'); end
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
    assert(exist(indexFile,'file') == 2,'Missing index file %s',indexFile);
    T = readtable(indexFile,'Delimiter',',');
    keys = {'frame','frames','ticket','edge_seq','level','start_tick','end_tick', ...
            'offset_bytes','size_bytes','expected_low_ticks','expected_high_ticks', ...
            'tolerance_ppm','crc32'};
    assert(all(ismember(keys,T.Properties.VariableNames)),'Missing ADC_FRAMES CSV fields.');
    N = height(T);
    assert(N>=1 && N<=1024,'Invalid CSV frame count.');
    values = T{:,keys};
    assert(isnumeric(values) && all(isfinite(values(:)) & values(:)>=0 & ...
        values(:)==fix(values(:)) & values(:)<2^32),'Invalid CSV value.');
    assert(isequal(T.frame,(1:N)') && all(T.frames==N & T.ticket==T.ticket(1)), ...
        'Inconsistent frame numbers, count or ticket.');
    assert(all(ismember(T.level,[0 1])) && all(abs(diff(T.level))==1) && ...
        all(mod(diff(T.edge_seq),2^32)==1) && all(T.start_tick(2:end)==T.end_tick(1:end-1)), ...
        'Discontinuous F13 edge, level or timestamp.');
    % Timestamps wrap at 2^32 ticks.
    ticks = mod(T.end_tick-T.start_tick,2^32);
    nominal = T.expected_low_ticks;
    nominal(T.level==1) = T.expected_high_ticks(T.level==1);
    tol = max(2,ceil(nominal.*T.tolerance_ppm/1e6));
    assert(all(ticks>=250 & ticks<=2500000 & T.tolerance_ppm<=100000 & ...
        abs(ticks-nominal)<=tol),'Interval outside tolerance.');
    assert(all(T.size_bytes==ticks*32) && ...
        isequal(T.offset_bytes,[0;cumsum(T.size_bytes(1:end-1))]), ...
        'Invalid byte count or offset.');
    info = dir(path);
    assert(info.bytes==sum(T.size_bytes) && info.bytes<=2^32, ...
        'DAT size does not match CSV.');
    T.samples_per_ch = T.size_bytes/4;
    T.duration_us = T.samples_per_ch/fs*1e6;
    T.start_s = T.offset_bytes/(4*fs);
    validateattributes(first,{'numeric'},{'scalar','integer','>=',1,'<=',N});
    validateattributes(n,{'numeric'},{'scalar','integer','>=',1,'<=',N-first+1});
    last = first+n-1;
    S = T(first:last,:);
    S.last_idx = cumsum(S.samples_per_ch);
    S.first_idx = S.last_idx-S.samples_per_ch+1;
    fprintf('Frames %d, samples/ch %.0f, duration %.6f ms, bytes %.0f.\n', ...
        N,sum(T.samples_per_ch),sum(T.duration_us)/1000,info.bytes);

    [fid,msg] = fopen(path,'rb');
    assert(fid>=0,'Cannot open DAT file. %s',msg);
    closeFile = onCleanup(@() fclose(fid)); %#ok<NASGU>
    assert(usejava('jvm'),'CRC32 requires the MATLAB JVM.');
    crc = java.util.zip.CRC32();
    [~,~,endian] = computer;
    m00 = zeros(S.last_idx(end),1,'int16');
    m02 = zeros(size(m00),'int16');
    if allCRC, rows = 1:N; else, rows = first:last; end
    assert(fseek(fid,T.offset_bytes(rows(1)),'bof')==0,'Cannot seek to selected frame.');
    for i = rows
        [raw,count] = fread(fid,T.size_bytes(i),'*uint8');
        assert(count==T.size_bytes(i),'Short read in frame %d.',i);
        crc.reset();
        crc.update(typecast(raw,'int8'));
        assert(double(crc.getValue())==T.crc32(i),'CRC32 mismatch in frame %d.',i);
        if i>=first && i<=last

            % Each column is one beat, m00 first, then m02.
            words = reshape(typecast(raw,'int16'),16,[]);
            if endian=='B', words = swapbytes(words); end
            k = i-first+1;
            a = S.first_idx(k); b = S.last_idx(k);
            m00(a:b) = reshape(words(1:8,:),[],1);
            m02(a:b) = reshape(words(9:16,:),[],1);
        end
        if allCRC && mod(i,100)==0, fprintf('Checked %d/%d frames.\n',i,N); end
    end
    fprintf('CRC32 passed for %d frames. Loaded %d to %d, %.0f samples/ch.\n', ...
        numel(rows),first,last,numel(m00));
    disp(S(1:min(5,n),{'frame','edge_seq','level','duration_us','samples_per_ch','first_idx','last_idx'}));
end

function plotCapture(m00,m02,entry,fs,start,span)
    L = entry.samples_per_ch;
    validateattributes(start,{'numeric'},{'integer','scalar','>=',1,'<=',L});
    validateattributes(span,{'numeric'},{'integer','scalar','positive'});
    idx = start:min(start+span-1,L);

    M = 2^floor(log2(min(65536,L)));
    win = 0.5-0.5*cos(2*pi*(0:M-1)'/M);
    freq = (0:M/2)'*fs/M/1e6;
    channels = {m00,m02};
    names = {'m00','m02'};
    colors = [0.02 0.35 0.68; 0.78 0.29 0.06];
    levels = {'LOW','HIGH'};
    caption = sprintf('ADC frame %d | F13 %s | %d samples/ch | %.3f us', ...
        entry.frame,levels{entry.level+1},L,entry.duration_us);
    figure('Name',caption,'NumberTitle','off','Color','w','Position',[80 80 1280 690]);
    for k = 1:2
        x = channels{k};
        subplot(2,2,2*k-1);
        plot((idx-1)*1e9/fs,x(idx),'Color',colors(k,:),'LineWidth',1);
        grid on; axis tight
        xlabel('Time (ns)'); ylabel('Raw code (int16)');
        title(sprintf('%s   samples %d to %d',names{k},idx(1),idx(end)));
        sig = double(x(1:M));
        mag = abs(fft((sig-mean(sig)).*win))/sum(win);
        mag = mag(1:M/2+1);
        mag(2:end-1) = 2*mag(2:end-1);
        subplot(2,2,2*k);
        plot(freq,20*log10(max(mag/32768,1e-8)),'Color',colors(k,:));
        grid on; axis tight; xlim([0 fs/2e6]);
        xlabel('Frequency (MHz)'); ylabel('Amplitude (dBFS)');
        title(sprintf('%s   spectrum (first %d samples)',names{k},M));
    end
end
