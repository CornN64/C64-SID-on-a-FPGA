if ~exist('s','var')
    s = serial('COM1','BaudRate',115200);
    fopen(s);
    %s = 1;   %screen
end

fileID = fopen('ghouls-n-ghosts.txt');

C = textscan(fileID,'%s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s');
fclose(fileID);

fwrite(s,'W1500');
flt=0;
vol='0';
upd=false;
tic;

for i=1:numel(C{1,1})
    %Volume/filter
    if C{1,26}{i}(1)~='.'   %Res/ch
		fwrite(s,['w' char(23) char(hex2dec(C{1,26}{i}))]);
    end
    
    if C{1,25}{i}(1)~='.'    %Fcut
		fwrite(s,['w' char(22) char(hex2dec(C{1,25}{i}(1:2)))]);
    end
    
    if C{1,28}{i}(1)~='.'  %volume
        upd=true;
        vol=C{1,28}{i}(1);
    end

    if C{1,27}{i}(1)~='.'   %Filter mode
        upd=true;
        switch C{1,27}{i}
            case 'Off'
                flt=0;
            case 'Low'
                flt=1;
            case 'Bnd'
                flt=2;
            case 'L+B'
                flt=3;
            case 'Hi '
                flt=4;
            case 'L+H'
                flt=5;
            case 'B+H'
                flt=6;
            case 'LBH'
                flt=7;
        end
    end
    if upd==true  %Set volume and filter mode
        upd=false;
		fwrite(s,['w' char(24) char(16*flt+hex2dec(vol))]);
    end
    
    %Voice 1
    if C{1,4}{i}(1)~='.'  %Freq
        fwrite(s,['w' char(0) char(hex2dec(C{1,4}{i}(3:4))) 'w' char(1) char(hex2dec(C{1,4}{i}(1:2)))]);
    end
    if C{1,9}{i}(1)~='.'   %PWM
        fwrite(s,['w' char(3) char(hex2dec(C{1,9}{i}(1))) 'w' char(2) char(hex2dec(C{1,9}{i}(2:3)))]);
    end
    if C{1,8}{i}(1)~='.'  %ADSR
        fwrite(s,[ 'w' char(6) char(hex2dec(C{1,8}{i}(3:4))) 'w' char(5) char(hex2dec(C{1,8}{i}(1:2)))]);
    end
    if C{1,7}{i}(1)~='.'    %CTRL
		fwrite(s,['w' char(4) char(hex2dec(C{1,7}{i}))]);
    end
    
    %Voice 2
    if C{1,11}{i}(1)~='.'  %Freq
        fwrite(s,['w' char(7) char(hex2dec(C{1,11}{i}(3:4))) 'w' char(8) char(hex2dec(C{1,11}{i}(1:2)))]);
    end
    if C{1,16}{i}(1)~='.'  %PWM
        fwrite(s,['w' char(10) char(hex2dec(C{1,16}{i}(1))) 'w' char(9) char(hex2dec(C{1,16}{i}(2:3)))]);
    end
    if C{1,15}{i}(1)~='.'  %ADSR
        fwrite(s,[ 'w' char(13) char(hex2dec(C{1,15}{i}(3:4))) 'w' char(12) char(hex2dec(C{1,15}{i}(1:2)))]);
    end
    if C{1,14}{i}(1)~='.'    %CTRL
		fwrite(s,['w' char(11) char(hex2dec(C{1,14}{i}))]);
    end
    
    %Voice 3
    if C{1,18}{i}(1)~='.'  %Freq
        fwrite(s,['w' char(14) char(hex2dec(C{1,18}{i}(3:4))) 'w' char(15) char(hex2dec(C{1,18}{i}(1:2)))]);
    end
    if C{1,23}{i}(1)~='.'  %PWM
        fwrite(s,['w' char(17) char(hex2dec(C{1,23}{i}(1))) 'w' char(16) char(hex2dec(C{1,23}{i}(2:3)))]);
    end
    if C{1,22}{i}(1)~='.'  %ADSR
        fwrite(s,[ 'w' char(20) char(hex2dec(C{1,22}{i}(3:4))) 'w' char(19) char(hex2dec(C{1,22}{i}(1:2)))]);
    end
    if C{1,21}{i}(1)~='.'    %CTRL
		fwrite(s,['w' char(18) char(hex2dec(C{1,21}{i}))]);
    end
    
    %fwrite(s,sprintf('\n'));
    while toc < 0.02; end;    %wait until 20ms has passed
    tic;
end

fwrite(s,'W0410');  fwrite(s,'W0B10');  fwrite(s,'W1210'); %WAVE/GATE
fclose(s);
