"""A captive portal: answers every request, for anything, with a login page."""
import http.server


class Portal(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        page = b'<html><title>Hotel WiFi</title>Please enter your room number.</html>'
        self.send_response(200)
        self.send_header('Content-Type', 'text/html')
        self.send_header('Content-Length', str(len(page)))
        self.end_headers()
        self.wfile.write(page)

    do_HEAD = do_POST = do_GET

    def log_message(self, *args):
        pass


server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Portal)
print(f'portal on :{server.server_address[1]}', flush=True)
server.serve_forever()
