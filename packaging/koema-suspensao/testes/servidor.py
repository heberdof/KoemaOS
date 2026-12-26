# A web server on 127.0.0.1 that stands in for the repository's: it serves a folder, keeps what is sent to it by PUT,
# and writes every request down. Usage: servidor.py <folder> <file for the port> <file for the requests>
# The file <file for the requests>.modo makes it a bad server: `desvia` redirects to /desvio/, `sem-tamanho` does not say
# how long the answer is, `lento` gives one byte a second, `hora <seconds>` tells the time with that error,
# `recusa <end of a path>` refuses what is sent there.
import email.utils, http.server, os, sys, time

pasta, porta, pedidos = sys.argv[1:]


class Servidor(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a):
        super().__init__(*a, directory=pasta)

    def anota(self):
        with open(pedidos, "a") as f:
            f.write(f"{self.command} {self.path}\n" + "".join(f"  {k.lower()}: {v}\n" for k, v in self.headers.items()))

    def modo(self):
        try:
            return (open(pedidos + ".modo").read().split() + ["", ""])[:2]
        except FileNotFoundError:
            return ["", ""]

    def date_time_string(self, timestamp=None):
        nome, valor = self.modo()
        if timestamp is None and nome == "hora":
            timestamp = time.time() + int(valor)
        return email.utils.formatdate(timestamp, usegmt=True)

    def do_GET(self):
        self.anota()
        nome = self.modo()[0]
        if nome == "desvia" and not self.path.startswith("/desvio/"):
            self.send_response(302)
            self.send_header("Location", "/desvio" + self.path)
            self.send_header("Content-Length", "0")
            self.end_headers()
        elif nome in ("sem-tamanho", "lento"):
            corpo = open(os.path.join(pasta, self.path.lstrip("/")), "rb").read()
            self.send_response(200)
            self.end_headers()
            for i in range(0, len(corpo), 1 if nome == "lento" else len(corpo)):
                self.wfile.write(corpo[i : i + 1] if nome == "lento" else corpo)
                time.sleep(nome == "lento")
        else:
            super().do_GET()

    def do_PUT(self):
        self.anota()
        corpo = self.rfile.read(int(self.headers["Content-Length"]))
        nome, valor = self.modo()
        if nome == "recusa" and self.path.endswith(valor):
            self.send_error(500)
            return
        destino = os.path.join(pasta, self.path.lstrip("/"))
        os.makedirs(os.path.dirname(destino), exist_ok=True)
        with open(destino, "wb") as f:
            f.write(corpo)
        self.send_response(200)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def handle(self):
        try:
            super().handle()
        except (BrokenPipeError, ConnectionResetError):
            pass  # whoever asked gave up

    def log_message(self, *a):
        pass


s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Servidor)
with open(porta + ".novo", "w") as f:
    f.write(str(s.server_port))
os.rename(porta + ".novo", porta)
s.serve_forever()
