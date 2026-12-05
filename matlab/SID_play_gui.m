function SID_play_gui
% Select a PSID tune, emulate its player routine, and stream SID writes.
% JIT-friendly rewrite of SID_play_gui: numeric opcode dispatch, no nested
% functions inside the interpreter, vectorised register streaming.
% Walter Puccio + AI 2026

BaudRate = 115200;

window = figure('Name', 'SID RS232 Player', 'NumberTitle', 'off', ...
    'MenuBar', 'none', 'ToolBar', 'none', 'Position', [300 250 570 300], ...
    'Resize', 'off', 'CloseRequestFcn', @closeWindow);
uicontrol(window, 'Style', 'text', 'String', 'SID / PSID file', ...
    'HorizontalAlignment', 'left', 'Position', [20 255 110 22]);
fileBox = uicontrol(window, 'Style', 'edit', 'String', '', ...
    'HorizontalAlignment', 'left', 'Position', [130 255 325 25]);
uicontrol(window, 'Style', 'pushbutton', 'String', 'Browse...', ...
    'Position', [465 255 85 25], 'Callback', @browseFile);
uicontrol(window, 'Style', 'text', 'String', 'Song', ...
    'HorizontalAlignment', 'left', 'Position', [20 210 45 22]);
songBox = uicontrol(window, 'Style', 'popupmenu', 'String', {'1'}, ...
    'Position', [65 210 75 25]);
uicontrol(window, 'Style', 'text', 'String', 'COM port', ...
    'HorizontalAlignment', 'left', 'Position', [150 210 65 22]);
portBox = uicontrol(window, 'Style', 'popupmenu', ...
    'String', {'(no COM ports found)'}, 'Position', [215 210 100 25]);
uicontrol(window, 'Style', 'pushbutton', 'String', 'Refresh', ...
    'Position', [320 210 65 25], 'Callback', @refreshPorts);
uicontrol(window, 'Style', 'text', 'String', 'Clock', ...
    'HorizontalAlignment', 'left', 'Position', [390 210 45 22]);
rateBox = uicontrol(window, 'Style', 'popupmenu', ...
    'String', {'PAL 50 Hz', 'NTSC 60 Hz'}, 'Position', [435 210 115 25]);
playButton = uicontrol(window, 'Style', 'pushbutton', 'String', 'Play', ...
    'Position', [150 150 100 35], 'Callback', @playTune);
uicontrol(window, 'Style', 'pushbutton', 'String', 'Stop', ...
    'Position', [270 150 100 35], 'Callback', @stopButton);
statusText = uicontrol(window, 'Style', 'text', ...
    'String', ['Choose a PSID file. Direct-play PSID only; ' ...
    'IRQ-driven RSID players and undocumented opcodes are not supported. ' ...
    'C64 ROM and hardware emulation is limited.'], ...
    'HorizontalAlignment', 'left', ...
    'Position', [20 40 530 90]);

tune = [];
machine = [];
tables = sid_tables;
serialObject = [];
playTimer = [];
lastSent = zeros(1, 32);
frameCount = 0;
cycleLimit = 19705;
playing = false;
refreshPorts([], []);

    function browseFile(~, ~)
        [name, folder] = uigetfile( ...
            {'*.sid;*.psid', 'SID music files (*.sid, *.psid)'}, ...
            'Select a PSID tune');
        if isequal(name, 0)
            return;
        end
        path = fullfile(folder, name);
        set(fileBox, 'String', path);
        try
            tune = sid_read_psid(path);
            set(songBox, 'String', arrayfun(@num2str, ...
                1:tune.SongCount, 'UniformOutput', false), ...
                'Value', tune.StartSong);
            set(statusText, 'String', sprintf('%s\n%s - %s\n%d songs; PSID v%d; load $%04X, init $%04X, play $%04X\nIRQ/RSID, undocumented opcodes, and full ROM/hardware emulation are not supported.', ...
                tune.Title, tune.Author, tune.Release, tune.SongCount, ...
                tune.Version, tune.LoadAddress, tune.InitAddress, tune.PlayAddress));
        catch exception
            tune = [];
            errordlg(exception.message, 'Cannot load SID file', 'modal');
        end
    end

    function refreshPorts(~, ~)
        previousPorts = get(portBox, 'String');
        previousPort = '';
        if iscell(previousPorts) && ~isempty(previousPorts)
            previousIndex = get(portBox, 'Value');
            if previousIndex <= numel(previousPorts)
                previousPort = previousPorts{previousIndex};
            end
        end
        try
            serialInfo = instrhwinfo('serial');
            availablePorts = serialInfo.AvailableSerialPorts;
        catch exception
            set(portBox, 'String', {'(port scan failed)'}, ...
                'Value', 1, 'Enable', 'off');
            set(statusText, 'String', sprintf( ...
                'Could not enumerate COM ports: %s', exception.message));
            errordlg(exception.message, 'COM port scan failed', 'modal');
            return;
        end

        if isempty(availablePorts)
            set(portBox, 'String', {'(no COM ports found)'}, ...
                'Value', 1, 'Enable', 'off');
            set(statusText, 'String', ...
                'No serial ports detected. Connect the adapter and refresh.');
            return;
        end

        availablePorts = availablePorts(:).';
        selectedPort = find(strcmp(availablePorts, previousPort), 1);
        if isempty(selectedPort)
            selectedPort = find(strcmpi(availablePorts, 'COM1'), 1);
        end
        if isempty(selectedPort)
            selectedPort = 1;
        end
        set(portBox, 'String', availablePorts, ...
            'Value', selectedPort, 'Enable', 'on');
    end

    function playTune(~, ~)
        if playing
            return;
        end
        path = get(fileBox, 'String');
        if isempty(tune) || ~strcmp(tune.Filename, path)
            try
                tune = sid_read_psid(path);
            catch exception
                errordlg(exception.message, 'Cannot load SID file', 'modal');
                return;
            end
        end
        availablePorts = get(portBox, 'String');
        port = availablePorts{get(portBox, 'Value')};
        if isempty(port) || port(1) == '('
            errordlg('No COM port is selected. Connect the adapter and refresh the list.', ...
                'Invalid COM port', 'modal');
            return;
        end
        try
            serialObject = serial(port, 'BaudRate', BaudRate);
            fopen(serialObject);
            machine.Memory = tune.Memory;
            machine.SID = zeros(1, 32);
            machine.Dirty = false(1, 32);
            lastSent = -ones(1, 32);
            frameCount = 0;
            songNumber = get(songBox, 'Value');
            machine = sid_execute(machine, tables, tune.InitAddress, ...
                songNumber - 1, 0, 0, 1000000);
            fwrite(serialObject, uint8('W1500'), 'uint8');
            sendRegisters(true);
            if get(rateBox, 'Value') == 1
                framePeriod = 1 / 50;
                cycleLimit = 19705;
            else
                framePeriod = 1 / 60;
                cycleLimit = 17045;
            end
            playTimer = timer('ExecutionMode', 'fixedRate', ...
                'BusyMode', 'drop', 'Period', framePeriod, ...
                'TimerFcn', @playFrame);
            playing = true;
            set(playButton, 'Enable', 'off');
            set(statusText, 'String', sprintf('Playing %s on %s at %d Hz.', ...
                tune.Title, port, round(1 / framePeriod)));
            start(playTimer);
        catch exception
            stopPlayback(false);
            errordlg(exception.message, 'SID playback failed', 'modal');
        end
    end

    function playFrame(~, ~)
        try
            machine = sid_execute(machine, tables, tune.PlayAddress, ...
                0, 0, 0, cycleLimit);
            sendRegisters(false);
            frameCount = frameCount + 1;
            if mod(frameCount, 50) == 0
                set(statusText, 'String', sprintf('Playing %s - %d frames.', ...
                    tune.Title, frameCount));
            end
        catch exception
            stopPlayback(true);
            errordlg(exception.message, 'SID playback stopped');
        end
    end

    function sendRegisters(initial)
        if isempty(serialObject) || ~isvalid(serialObject)
            return;
        end
        dirty = machine.Dirty;
        if initial
            dirty = true(1, 32);
        end
        index = find(dirty(1:25) & (machine.SID(1:25) ~= lastSent(1:25)));
        if isempty(index)
            return;
        end
        payload = uint8([repmat(double('w'), 1, numel(index)); ...
            index - 1; machine.SID(index)]);
        fwrite(serialObject, payload(:), 'uint8');
        lastSent(index) = machine.SID(index);
    end

    function stopButton(~, ~)
        stopPlayback(true);
    end

    function stopPlayback(sendGateOff)
        if ~isempty(playTimer) && isvalid(playTimer)
            stop(playTimer);
            delete(playTimer);
        end
        playTimer = [];
        if ~isempty(serialObject)
            if sendGateOff && playing
                fwrite(serialObject, uint8([119 4 16 119 11 16 119 18 16]), 'uint8');
            end
            fclose(serialObject);
            delete(serialObject);
        end
        serialObject = [];
        playing = false;
        set(playButton, 'Enable', 'on');
        if sendGateOff
            set(statusText, 'String', 'Stopped.');
        end
    end

    function closeWindow(~, ~)
        stopPlayback(true);
        delete(window);
    end
end

function tune = sid_read_psid(filename)
% Read a PSID file and prepare its C64 memory image.
fid = fopen(filename, 'rb');
if fid < 0
    error('SID:FileOpen', 'Could not open %s.', filename);
end
closeFile = onCleanup(@() fclose(fid));
bytes = fread(fid, Inf, '*uint8').';

if numel(bytes) < hex2dec('76')
    error('SID:InvalidFile', 'File is too short to contain a SID header.');
end
magic = char(bytes(1:4));
if strcmp(magic, 'RSID')
    error('SID:UnsupportedRSID', ...
        'RSID files are not supported by this lightweight PSID emulator.');
elseif ~strcmp(magic, 'PSID')
    error('SID:InvalidFile', 'The selected file is not a PSID file.');
end

version = readWord(bytes, 5);
dataOffset = readWord(bytes, 7);
if version < 1 || version > 4
    error('SID:UnsupportedVersion', 'PSID version %d is not supported.', version);
end
minimumHeader = hex2dec('76');
if version >= 2
    minimumHeader = hex2dec('7C');
end
if dataOffset < minimumHeader || dataOffset >= numel(bytes)
    error('SID:InvalidFile', 'The PSID data offset is invalid.');
end

loadAddress = readWord(bytes, 9);
initAddress = readWord(bytes, 11);
playAddress = readWord(bytes, 13);
songCount = readWord(bytes, 15);
startSong = readWord(bytes, 17);
if songCount < 1 || startSong < 1 || startSong > songCount
    error('SID:InvalidFile', 'The song count or start song is invalid.');
end
if loadAddress == 0
    if dataOffset + 1 >= numel(bytes)
        error('SID:InvalidFile', 'The embedded load address is missing.');
    end
    loadAddress = double(bytes(dataOffset + 1)) + ...
        256 * double(bytes(dataOffset + 2));
    dataOffset = dataOffset + 2;
end

payload = bytes(dataOffset + 1:end);
if isempty(payload) || loadAddress < 2 || loadAddress + numel(payload) > 65536
    error('SID:InvalidFile', 'The program does not fit in C64 memory.');
end
if initAddress == 0
    initAddress = loadAddress;
end
if playAddress == 0
    error('SID:UnsupportedPlayer', ...
        'This tune has no direct play address and requires IRQ emulation.');
end

tune.Memory = zeros(1, 65536, 'uint8');
tune.Memory(loadAddress + 1:loadAddress + numel(payload)) = payload;
tune.Version = version;
tune.LoadAddress = loadAddress;
tune.InitAddress = initAddress;
tune.PlayAddress = playAddress;
tune.SongCount = songCount;
tune.StartSong = startSong;
tune.Title = readText(bytes, 23, 32);
tune.Author = readText(bytes, 55, 32);
tune.Release = readText(bytes, 87, 32);
tune.Filename = filename;
end

function value = readWord(bytes, offset)
value = 256 * double(bytes(offset)) + double(bytes(offset + 1));
end

function value = readText(bytes, offset, length)
raw = bytes(offset:offset + length - 1);
raw = raw(raw ~= 0);
value = strtrim(char(raw));
if isempty(value)
    value = '(unknown)';
end
end

function tables = sid_tables
% Per-opcode numeric dispatch tables. Ids match the switches in sid_execute:
% addressing modes 0=IMP 1=ACC 2=IMM 3=REL 4=ZP 5=ZPX 6=ZPY 7=ABS 8=ABSX
% 9=ABSY 10=INDX 11=INDY 12=IND.
    opIMP = 0; opACC = 1; opIMM = 2; opREL = 3; opZP = 4; opZPX = 5;
    opZPY = 6; opABS = 7; opABSX = 8; opABSY = 9; opINDX = 10; opINDY = 11;
    opIND = 12;

    op = zeros(1, 256);      % 0 = unsupported opcode
    md = zeros(1, 256);

    % The eight regular opcode groups (mod(code, 4) == 1), by group index.
    groupOps = [10 9 11 7 4 1 12 8];  % ORA AND EOR ADC STA LDA CMP SBC
    groupModeOf = zeros(1, 32);
    groupModeOf([2 6 10 14 18 22 26 30]) = ...
        [opINDX opZP opIMM opABS opINDY opZPX opABSY opABSX];
    for group = 0:7
        for sub = [2 6 10 14 18 22 26 30]
            if groupOps(group + 1) == 4 && groupModeOf(sub) == opIMM
                continue;                       % STA immediate does not exist
            end
            op(group * 32 + sub) = groupOps(group + 1);
            md(group * 32 + sub) = groupModeOf(sub);
        end
    end

    % Everything outside the mod(code,4)==1 groups, as [opcode op mode]
    % triples. This mirrors the supported set of the original decode().
    extra = [ ...
        hex2dec('00') 40 opIMP; hex2dec('06') 16 opZP;  hex2dec('08') 33 opIMP; ...
        hex2dec('0A') 16 opACC; hex2dec('0E') 16 opABS; hex2dec('10') 47 opREL; ...
        hex2dec('16') 16 opZPX; hex2dec('18') 50 opIMP; hex2dec('1E') 16 opABSX; ...
        hex2dec('20') 37 opABS; hex2dec('24') 15 opZP;  hex2dec('26') 18 opZP; ...
        hex2dec('2C') 15 opABS; ...
        hex2dec('28') 35 opIMP; hex2dec('2A') 18 opACC; hex2dec('2E') 18 opABS; ...
        hex2dec('30') 46 opREL; hex2dec('36') 18 opZPX; hex2dec('38') 51 opIMP; ...
        hex2dec('3E') 18 opABSX; hex2dec('40') 39 opIMP; hex2dec('46') 17 opZP; ...
        hex2dec('48') 32 opIMP; hex2dec('4A') 17 opACC; hex2dec('4E') 17 opABS; ...
        hex2dec('4C') 36 opABS; ...
        hex2dec('50') 48 opREL; hex2dec('56') 17 opZPX; hex2dec('58') 52 opIMP; ...
        hex2dec('5E') 17 opABSX; hex2dec('60') 38 opIMP; hex2dec('66') 19 opZP; ...
        hex2dec('68') 34 opIMP; hex2dec('6A') 19 opACC; hex2dec('6E') 19 opABS; ...
        hex2dec('6C') 36 opIND; ...
        hex2dec('70') 49 opREL; hex2dec('76') 19 opZPX; hex2dec('78') 53 opIMP; ...
        hex2dec('7E') 19 opABSX; hex2dec('84') 6 opZP;  hex2dec('86') 5 opZP; ...
        hex2dec('88') 25 opIMP; hex2dec('8A') 28 opIMP; hex2dec('8C') 6 opABS; ...
        hex2dec('8E') 5 opABS; hex2dec('90') 42 opREL;  hex2dec('94') 6 opZPX; ...
        hex2dec('96') 5 opZPY; hex2dec('98') 29 opIMP;  hex2dec('9A') 31 opIMP; ...
        hex2dec('A0') 3 opIMM; hex2dec('A2') 2 opIMM;   hex2dec('A4') 3 opZP; ...
        hex2dec('A6') 2 opZP;  hex2dec('A8') 27 opIMP;  hex2dec('AA') 26 opIMP; ...
        hex2dec('AC') 3 opABS; hex2dec('AE') 2 opABS;   hex2dec('B0') 43 opREL; ...
        hex2dec('B4') 3 opZPX; hex2dec('B6') 2 opZPY;   hex2dec('B8') 56 opIMP; ...
        hex2dec('BA') 30 opIMP; hex2dec('BC') 3 opABSX; hex2dec('BE') 2 opABSY; ...
        hex2dec('C0') 14 opIMM; hex2dec('C4') 14 opZP;  hex2dec('C6') 21 opZP; ...
        hex2dec('C8') 23 opIMP; hex2dec('CA') 24 opIMP; hex2dec('CC') 14 opABS; ...
        hex2dec('CE') 21 opABS; hex2dec('D0') 45 opREL; hex2dec('D6') 21 opZPX; ...
        hex2dec('D8') 54 opIMP; hex2dec('DE') 21 opABSX; hex2dec('E0') 13 opIMM; ...
        hex2dec('E4') 13 opZP; hex2dec('E6') 20 opZP;   hex2dec('E8') 22 opIMP; ...
        hex2dec('EA') 57 opIMP; hex2dec('EC') 13 opABS; hex2dec('EE') 20 opABS; ...
        hex2dec('F0') 44 opREL; hex2dec('F6') 20 opZPX; hex2dec('F8') 55 opIMP; ...
        hex2dec('FE') 20 opABSX];
    for row = 1:size(extra, 1)
        op(extra(row, 1) + 1) = extra(row, 2);
        md(extra(row, 1) + 1) = extra(row, 3);
    end

    % Mode base cycles (index = mode id + 1).
    staticCycles = [2 2 2 2 3 4 4 4 4 4 6 5 5];
    % All flag arrays below are 1-based, so entry positions are op id + 1.
    storeOps = false(1, 59);
    storeOps([4 5 6] + 1) = true;             % STA STX STY
    rmwOps = false(1, 59);
    rmwOps([16 17 18 19 20 21] + 1) = true;   % ASL LSR ROL ROR INC DEC
    indexedRead = false(1, 13);
    indexedRead([opABSX + 1 opABSY + 1 opINDY + 1]) = true;
    override = zeros(1, 59);
    override([37 38 39 32 33 34 35] + 1) = 6; % JSR RTS RTI PHA PHP PLA PLP
    override(40 + 1) = 7;                     % BRK

    cycles = zeros(1, 256);
    penalty = zeros(1, 256);
    for code = 0:255
        if op(code + 1) == 0
            continue;
        end
        operationId = op(code + 1);
        modeId = md(code + 1);
        cyc = staticCycles(modeId + 1);
        if storeOps(operationId + 1) && indexedRead(modeId + 1)
            cyc = cyc + 1;
        end
        if rmwOps(operationId + 1) && modeId ~= opACC && modeId ~= opIMP
            if modeId == opABSX
                cyc = cyc + 3;
            else
                cyc = cyc + 2;
            end
        end
        if override(operationId + 1) ~= 0
            cyc = override(operationId + 1);
        end
        cycles(code + 1) = cyc;
        penalty(code + 1) = indexedRead(modeId + 1) && ...
            ~storeOps(operationId + 1) && ~rmwOps(operationId + 1);
    end

    tables = struct('op', op, 'mode', md, 'cycles', cycles, 'penalty', penalty);
end

function [machine, cycles] = sid_execute(machine, tables, address, a, x, y, cycleLimit)
% Run one PSID routine until RTS returns to the synthetic caller.
% Flat, JIT-friendly body: no nested functions, no function handles, numeric
% dispatch on precomputed tables, memory array mirrors the SID register file
% so reads are a single index.
mem = machine.Memory;
sid = double(machine.SID);
dirty = false(1, 32);
opTable = tables.op;
modeTable = tables.mode;
cycleTable = tables.cycles;
penaltyTable = tables.penalty;
acc = double(a);
ix = double(x);
iy = double(y);
pc = double(address);
carry = false;
zero = false;
interrupt = true;
decimal = false;
overflow = false;
negative = false;
cycles = 0;
sidBase = hex2dec('D400');
sidEnd = hex2dec('D800');
mem(sidBase + 1:sidEnd) = uint8(repmat(sid, 1, (sidEnd - sidBase) / 32));
% Synthetic return address $FFFF on the stack, so RTS at the bottom exits.
mem(256 + 255 + 1) = uint8(255);
mem(256 + 254 + 1) = uint8(254);
sp = 253;

done = false;
for instruction = 1:50000
    if pc == 65535
        done = true;
        break;
    end
    opcode = double(double(mem(pc + 1)));
    pc = bitand(pc + 1, 65535);
    op = opTable(opcode + 1);
    if op == 0
        machine.Memory = mem;
        machine.SID = sid;
        machine.Dirty = dirty;
        error('SID:UnsupportedOpcode', ...
            'Unsupported 6502 opcode $%02X at $%04X.', opcode, pc);
    end
    md = modeTable(opcode + 1);
    cycles = cycles + cycleTable(opcode + 1);
    target = 0;
    base = 0;

    switch md
        case 2      % IMM
            operand = double(mem(pc + 1));
            pc = bitand(pc + 1, 65536 - 1);
        case 3      % REL
            operand = double(mem(pc + 1));
            pc = bitand(pc + 1, 65535);
        case 4      % ZP
            target = double(mem(pc + 1));
            pc = bitand(pc + 1, 65535);
            operand = double(mem(target + 1));
        case 5      % ZPX
            target = bitand(double(mem(pc + 1)) + ix, 255);
            pc = bitand(pc + 1, 65535);
            operand = double(mem(target + 1));
        case 6      % ZPY
            target = bitand(double(mem(pc + 1)) + iy, 255);
            pc = bitand(pc + 1, 65535);
            operand = double(mem(target + 1));
        case 7      % ABS
            target = double(mem(pc + 1)) + 256 * double(mem(pc + 2));
            pc = bitand(pc + 2, 65535);
            operand = double(mem(target + 1));
        case 8      % ABSX
            base = double(mem(pc + 1)) + 256 * double(mem(pc + 2));
            pc = bitand(pc + 2, 65535);
            target = bitand(base + ix, 65535);
            operand = double(mem(target + 1));
        case 9      % ABSY
            base = double(mem(pc + 1)) + 256 * double(mem(pc + 2));
            pc = bitand(pc + 2, 65535);
            target = bitand(base + iy, 65535);
            operand = double(mem(target + 1));
        case 10     % INDX
            pointer = bitand(double(mem(pc + 1)) + ix, 255);
            pc = bitand(pc + 1, 65535);
            target = double(mem(pointer + 1)) + 256 * double(mem(bitand(pointer + 1, 255) + 1));
            operand = double(mem(target + 1));
        case 11     % INDY
            pointer = double(mem(pc + 1));
            pc = bitand(pc + 1, 65535);
            base = double(mem(pointer + 1)) + 256 * double(mem(bitand(pointer + 1, 255) + 1));
            target = bitand(base + iy, 65535);
            operand = double(mem(target + 1));
        case 12     % IND
            pointer = double(mem(pc + 1)) + 256 * double(mem(pc + 2));
            pc = bitand(pc + 2, 65535);
            target = double(mem(pointer + 1)) + ...
                256 * double(mem(bitand(pointer, 65280) + bitand(pointer + 1, 255) + 1));
            operand = 0;
        otherwise   % IMP, ACC
            operand = 0;
    end
    cycles = cycles + penaltyTable(opcode + 1) * ...
        (floor(base / 256) ~= floor(target / 256));

    switch op
        case 1      % LDA
            acc = operand;
            zero = operand == 0;
            negative = bitand(operand, 128) ~= 0;
        case 2      % LDX
            ix = operand;
            zero = operand == 0;
            negative = bitand(operand, 128) ~= 0;
        case 3      % LDY
            iy = operand;
            zero = operand == 0;
            negative = bitand(operand, 128) ~= 0;
        case 4      % STA
            value = acc;
            mem(target + 1) = value;
            if target >= sidBase && target < sidEnd
                reg = mod(target - sidBase, 32) + 1;
                sid(reg) = value;
                dirty(reg) = true;
                mem(sidBase + reg : 32 : sidEnd) = value;
            end
        case 5      % STX
            value = ix;
            mem(target + 1) = value;
            if target >= sidBase && target < sidEnd
                reg = mod(target - sidBase, 32) + 1;
                sid(reg) = value;
                dirty(reg) = true;
                mem(sidBase + reg : 32 : sidEnd) = value;
            end
        case 6      % STY
            value = iy;
            mem(target + 1) = value;
            if target >= sidBase && target < sidEnd
                reg = mod(target - sidBase, 32) + 1;
                sid(reg) = value;
                dirty(reg) = true;
                mem(sidBase + reg : 32 : sidEnd) = value;
            end
        case 7      % ADC
            old = acc;
            if decimal
                low = bitand(old, 15) + bitand(operand, 15) + carry;
                high = floor(old / 16) + floor(operand / 16);
                if low > 9, low = low + 6; end
                if low > 15, high = high + 1; end
                if high > 9, high = high + 6; end
                result = mod(floor(high) * 16 + mod(low, 16), 256);
                total = old + operand + carry;
                carry = total > 255;
                binaryResult = mod(total, 256);
                overflow = bitand(bitxor(old, binaryResult), 128) == 0 && ...
                    bitand(bitxor(old, operand), 128) ~= 0;
                zero = binaryResult == 0;
                negative = bitand(binaryResult, 128) ~= 0;
            else
                total = old + operand + carry;
                result = mod(total, 256);
                carry = total > 255;
                overflow = bitand(bitxor(old, result), 128) == 0 && ...
                    bitand(bitxor(old, operand), 128) ~= 0;
                zero = result == 0;
                negative = bitand(result, 128) ~= 0;
            end
            acc = result;
        case 8      % SBC
            old = acc;
            if decimal
                borrow = 1 - carry;
                low = bitand(old, 15) - bitand(operand, 15) - borrow;
                high = floor(old / 16) - floor(operand / 16);
                if low < 0
                    low = low - 6;
                    high = high - 1;
                end
                if high < 0, high = high - 6; end
                result = mod(floor(high) * 16 + mod(low, 16), 256);
                total = old + bitxor(operand, 255) + carry;
                carry = total > 255;
                binaryResult = mod(total, 255 + 1);
                overflow = bitand(bitxor(old, binaryResult), 128) ~= 0 && ...
                    bitand(bitxor(old, operand), 128) ~= 0;
                zero = binaryResult == 0;
                negative = bitand(binaryResult, 128) ~= 0;
            else
                total = old + bitxor(operand, 255) + carry;
                result = mod(total, 256);
                carry = total > 255;
                overflow = bitand(bitxor(old, result), 128) ~= 0 && ...
                    bitand(bitxor(old, operand), 128) ~= 0;
                zero = result == 0;
                negative = bitand(result, 128) ~= 0;
            end
            acc = result;
        case 9      % AND
            acc = bitand(acc, operand);
            zero = acc == 0;
            negative = bitand(acc, 128) ~= 0;
        case 10     % ORA
            acc = bitor(acc, operand);
            zero = acc == 0;
            negative = bitand(acc, 128) ~= 0;
        case 11     % EOR
            acc = bitxor(acc, operand);
            zero = acc == 0;
            negative = bitand(acc, 128) ~= 0;
        case 12     % CMP
            carry = acc >= operand;
            diff = mod(acc - operand, 256);
            zero = diff == 0;
            negative = bitand(diff, 128) ~= 0;
        case 13     % CPX
            carry = ix >= operand;
            diff = mod(ix - operand, 256);
            zero = diff == 0;
            negative = bitand(diff, 128) ~= 0;
        case 14     % CPY
            carry = iy >= operand;
            diff = mod(iy - operand, 256);
            zero = diff == 0;
            negative = bitand(diff, 128) ~= 0;
        case 15     % BIT
            zero = bitand(acc, operand) == 0;
            negative = bitand(operand, 128) ~= 0;
            overflow = bitand(operand, 64) ~= 0;
        case 16     % ASL
            if md == 1
                value = acc;
            else
                value = operand;
            end
            carry = bitand(value, 128) ~= 0;
            value = bitand(value * 2, 255);
            zero = value == 0;
            negative = bitand(value, 128) ~= 0;
            if md == 1
                acc = value;
            else
                mem(target + 1) = value;
                if target >= sidBase && target < sidEnd
                    reg = mod(target - sidBase, 32) + 1;
                    sid(reg) = value;
                    dirty(reg) = true;
                    mem(sidBase + reg : 32 : sidEnd) = value;
                end
            end
        case 17     % LSR
            if md == 1
                value = acc;
            else
                value = operand;
            end
            carry = bitand(value, 1) ~= 0;
            value = floor(value / 2);
            zero = value == 0;
            negative = bitand(value, 128) ~= 0;
            if md == 1
                acc = value;
            else
                mem(target + 1) = value;
                if target >= sidBase && target < sidEnd
                    reg = mod(target - sidBase, 32) + 1;
                    sid(reg) = value;
                    dirty(reg) = true;
                    mem(sidBase + reg : 32 : sidEnd) = value;
                end
            end
        case 18     % ROL
            if md == 1
                value = acc;
            else
                value = operand;
            end
            oldCarry = carry;
            carry = bitand(value, 128) ~= 0;
            value = bitand(value * 2 + oldCarry, 255);
            zero = value == 0;
            negative = bitand(value, 128) ~= 0;
            if md == 1
                acc = value;
            else
                mem(target + 1) = value;
                if target >= sidBase && target < sidEnd
                    reg = mod(target - sidBase, 32) + 1;
                    sid(reg) = value;
                    dirty(reg) = true;
                    mem(sidBase + reg : 32 : sidEnd) = value;
                end
            end
        case 19     % ROR
            if md == 1
                value = acc;
            else
                value = operand;
            end
            oldCarry = carry;
            carry = bitand(value, 1) ~= 0;
            value = floor(value / 2) + 128 * oldCarry;
            zero = value == 0;
            negative = bitand(value, 128) ~= 0;
            if md == 1
                acc = value;
            else
                mem(target + 1) = value;
                if target >= sidBase && target < sidEnd
                    reg = mod(target - sidBase, 32) + 1;
                    sid(reg) = value;
                    dirty(reg) = true;
                    mem(sidBase + reg : 32 : sidEnd) = value;
                end
            end
        case 20     % INC
            value = mod(operand + 1, 256);
            mem(target + 1) = value;
            zero = value == 0;
            negative = bitand(value, 128) ~= 0;
            if target >= sidBase && target < sidEnd
                reg = mod(target - sidBase, 32) + 1;
                sid(reg) = value;
                dirty(reg) = true;
                mem(sidBase + reg : 32 : sidEnd) = value;
            end
        case 21     % DEC
            value = mod(operand - 1, 256);
            mem(target + 1) = value;
            zero = value == 0;
            negative = bitand(value, 128) ~= 0;
            if target >= sidBase && target < sidEnd
                reg = mod(target - sidBase, 32) + 1;
                sid(reg) = value;
                dirty(reg) = true;
                mem(sidBase + reg : 32 : sidEnd) = value;
            end
        case 22     % INX
            ix = mod(ix + 1, 256);
            zero = ix == 0;
            negative = bitand(ix, 128) ~= 0;
        case 23     % INY
            iy = mod(iy + 1, 256);
            zero = iy == 0;
            negative = bitand(iy, 128) ~= 0;
        case 24     % DEX
            ix = mod(ix - 1, 256);
            zero = ix == 0;
            negative = bitand(ix, 128) ~= 0;
        case 25     % DEY
            iy = mod(iy - 1, 256);
            zero = iy == 0;
            negative = bitand(iy, 128) ~= 0;
        case 26     % TAX
            ix = acc;
            zero = ix == 0;
            negative = bitand(ix, 128) ~= 0;
        case 27     % TAY
            iy = acc;
            zero = iy == 0;
            negative = bitand(iy, 128) ~= 0;
        case 28     % TXA
            acc = ix;
            zero = acc == 0;
            negative = bitand(acc, 128) ~= 0;
        case 29     % TYA
            acc = iy;
            zero = acc == 0;
            negative = bitand(acc, 128) ~= 0;
        case 30     % TSX
            ix = sp;
            zero = ix == 0;
            negative = bitand(ix, 128) ~= 0;
        case 31     % TXS
            sp = ix;
        case 32     % PHA
            mem(256 + sp + 1) = acc;
            sp = bitand(sp - 1, 255);
        case 33     % PHP
            mem(256 + sp + 1) = 32 + 16 + carry + 2 * zero + 4 * interrupt + ...
                8 * decimal + 64 * overflow + 128 * negative;
            sp = bitand(sp - 1, 255);
        case 34     % PLA
            sp = bitand(sp + 1, 255);
            acc = double(mem(256 + sp + 1));
            zero = acc == 0;
            negative = bitand(acc, 128) ~= 0;
        case 35     % PLP
            sp = bitand(sp + 1, 255);
            value = double(mem(256 + sp + 1));
            carry = bitand(value, 1) ~= 0;
            zero = bitand(value, 2) ~= 0;
            interrupt = bitand(value, 4) ~= 0;
            decimal = bitand(value, 8) ~= 0;
            overflow = bitand(value, 64) ~= 0;
            negative = bitand(value, 128) ~= 0;
        case 36     % JMP
            pc = target;
        case 37     % JSR
            returnAddress = pc - 1;
            mem(256 + sp + 1) = floor(returnAddress / 256);
            sp = bitand(sp - 1, 255);
            mem(256 + sp + 1) = mod(returnAddress, 256);
            sp = bitand(sp - 1, 255);
            pc = target;
        case 38     % RTS
            sp = bitand(sp + 1, 255);
            low = double(mem(256 + sp + 1));
            sp = bitand(sp + 1, 255);
            high = double(mem(256 + sp + 1));
            pc = low + 256 * high + 1;
        case 39     % RTI
            sp = bitand(sp + 1, 255);
            value = double(mem(256 + sp + 1));
            carry = bitand(value, 1) ~= 0;
            zero = bitand(value, 2) ~= 0;
            interrupt = bitand(value, 4) ~= 0;
            decimal = bitand(value, 8) ~= 0;
            overflow = bitand(value, 64) ~= 0;
            negative = bitand(value, 128) ~= 0;
            sp = bitand(sp + 1, 255);
            low = double(mem(256 + sp + 1));
            sp = bitand(sp + 1, 255);
            high = double(mem(256 + sp + 1));
            pc = low + 256 * high;
        case {42, 43, 44, 45, 46, 47, 48, 49}   % branches
            taken = false;
            if op == 42
                taken = carry == 0;
            elseif op == 43
                taken = carry ~= 0;
            elseif op == 44
                taken = zero ~= 0;
            elseif op == 45
                taken = zero == 0;
            elseif op == 46
                taken = negative ~= 0;
            elseif op == 47
                taken = negative == 0;
            elseif op == 48
                taken = overflow == 0;
            else
                taken = overflow ~= 0;
            end
            if taken
                offset = operand;
                if offset >= 128
                    offset = offset - 256;
                end
                oldPage = floor(pc / 256);
                pc = bitand(pc + offset, 65535);
                cycles = cycles + 1 + (floor(pc / 256) ~= oldPage);
            end
        case 50
            carry = 0;
        case 51
            carry = 1;
        case 52
            interrupt = 0;
        case 53
            interrupt = 1;
        case 54
            decimal = 0;
        case 55
            decimal = 1;
        case 56
            overflow = 0;
        case 40     % BRK
            machine.Memory = mem;
            machine.SID = sid;
            machine.Dirty = dirty;
            error('SID:UnsupportedPlayer', ...
                'The tune invoked BRK; interrupt emulation is not available.');
    end

    if cycles > cycleLimit
        machine.Memory = mem;
        machine.SID = sid;
        machine.Dirty = dirty;
        error('SID:RoutineTimeout', ...
            '6502 routine at $%04X exceeded its %d-cycle budget.', address, cycleLimit);
    end
end
machine.Memory = mem;
machine.SID = sid;
machine.Dirty = dirty;
if ~done
    error('SID:RoutineTimeout', ...
        '6502 routine at $%04X did not return within 50000 instructions.', address);
end
end
