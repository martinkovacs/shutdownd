use std::io::{Read, Write};
use std::net::TcpListener;
use std::process::Command;

const OK: &[u8] = b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
const NOT_FOUND: &[u8] = b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
const CHECK: &[u8] = b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 15\r\nConnection: close\r\n\r\n{\"status\":true}";

fn main() {
    let ln = TcpListener::bind("0.0.0.0:8080").expect("bind failed");
    let mut buf = [0u8; 256];
    for stream in ln.incoming() {
        let Ok(mut s) = stream else { continue };
        let n = s.read(&mut buf).unwrap_or(0);
        let req = &buf[..n];
        if req.starts_with(b"GET /check ") {
            let _ = s.write_all(CHECK);
        } else if req.starts_with(b"GET /shutdown ") {
            let _ = s.write_all(OK);
            let _ = s.flush();
            drop(s);
            poweroff();
        } else {
            let _ = s.write_all(NOT_FOUND);
        }
    }
}

fn poweroff() {
    #[cfg(unix)]
    let _ = Command::new("systemctl").arg("poweroff").spawn();
}
