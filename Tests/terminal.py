"""Smoke-test the real terminal UI with public test data and a fake copy callback."""
import os, pty, re, select, sys, time, termios
def read_until(fd, marker, seconds=3):
    data = b''
    end = time.monotonic()+seconds
    while marker not in data and time.monotonic()<end:
        if select.select([fd], [], [], 0.1)[0]:
            try:
                data += os.read(fd,4096)
            except OSError:
                break
    assert marker in data, (marker, data)
    return data

def check(mode):
    pid,fd=pty.fork()
    if not pid:
        os.execl(sys.argv[1],sys.argv[1],"--tty")
    try:
        result=read_until(fd,b'View')
        assert b'COPY_CALLED' not in result and not re.search(rb'\d{6}',result)
        os.write(fd,b'\x1b[B')
        result+=read_until(fd,b'2 / 2')
        os.write(fd,b'\r')
        result+=read_until(fd,b'Copy and close')
        assert b'COPY_CALLED' not in result and re.search(rb'\d{6}',result)
        result+=read_until(fd,b'Copy and close',2)
        assert b'COPY_CALLED' not in result
        if mode=='copy':
            os.write(fd,b'\r')
        elif mode=='back':
            os.write(fd,b'b')
            result+=read_until(fd,b'View')
            os.write(fd,b'\x1b')
        elif mode=='interrupt':
            os.write(fd,b'\x03')
        result+=read_until(fd,b'confirmed' if mode=='copy' else b'dismissed',6)
        assert result.count(b'COPY_CALLED') == (1 if mode=='copy' else 0)
        assert b'\x1b[?1049l' in result
        assert termios.tcgetattr(fd)[3] & termios.ECHO
        assert os.waitpid(pid,0)[1]==0
        print("PASS terminal",mode)
    finally:
        os.close(fd)
for m in ['copy','back','interrupt','timeout']:
    check(m)
