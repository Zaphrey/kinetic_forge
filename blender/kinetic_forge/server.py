import socket
import threading
import traceback
from urllib.parse import parse_qs, urlparse
from . import export_keyframes
import bpy
import queue
from dataclasses import dataclass
from typing import Any, Callable, Literal

# What comes back through the reply queue: a result, or the exception the function raised
Reply = tuple[Literal["ok"], Any] | tuple[Literal["error"], BaseException]

@dataclass
class Job:
    run: Callable[[], Any]            # the function to run on the main thread
    reply: "queue.Queue[Reply]"       # where the main thread puts the answer

_jobs: queue.Queue[Job] = queue.Queue()


HOST = "127.0.0.1"
DEFAULT_PORT = 8080

latest_keyframe_data: bytes | None = None

def process_queue() -> float:
    while True:
        try:
            worker = _jobs.get_nowait()

            try:
                worker.reply.put(("ok", worker.run()))
            except Exception as e:
                worker.reply.put(("error", e))
        except queue.Empty:
            break

    return 0.1
        

def run_on_main_thread(func, timeout=5):
    reply: queue.Queue[Reply] = queue.Queue(maxsize=1)
    _jobs.put(Job(func, reply))

    success, content = reply.get(timeout=timeout)

    if success == "error":
        # print(content)
        raise Exception(content)

    return content

class Server():
    def __init__(self, port: int = DEFAULT_PORT):
        self.port = port
        self._stop = threading.Event()
        self._thread: threading.Thread | None = None
        self._listener: socket.socket | None = None

    # Binds here, so a port that's taken raises OSError to the caller instead of killing the
    # thread. Then runs serve() on a background thread, so Blender's UI keeps responding.
    # Daemon, so the thread never stops Blender from quitting.
    def start(self) -> None:
        if self._thread and self._thread.is_alive():
            return

        listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            listener.bind((HOST, self.port))
            listener.listen(5)
        except OSError:
            listener.close()
            raise

        # accept() would otherwise block forever, and the thread could never see stop()
        listener.settimeout(0.5)
        self._listener = listener

        self._stop.clear()
        self._thread = threading.Thread(target=self.serve, args=(listener,), name="KineticForgeServer", daemon=True)
        # Lets stop_stale_servers find this server after the add-on's modules are re-imported
        setattr(self._thread, "kinetic_forge_server", self)
        self._thread.start()

    # Frees the port straight away, then waits for the thread to finish
    def stop(self) -> None:
        self._stop.set()

        if self._listener:
            self._listener.close()
            self._listener = None

        if self._thread:
            self._thread.join(timeout=2)
            self._thread = None

    @staticmethod
    def http_response(status_code, body, content_type="text/plain; charset=utf-8"):
        descriptions = {
            200: "OK",
            400: "Bad Request",
            404: "Not Found",
            405: "Method Not Allowed",
            500: "Internal Server Error"
        }

        description = descriptions.get(status_code, "OK")

        response = (
            f"HTTP/1.1 {status_code} {description}\r\n"
            f"Content-Type: {content_type}\r\n"
            f"Content-Length: {len(body)}\r\n"
            f"connection: close\r\n"
            f"\r\n"
        )

        return response.encode("utf-8") + body

    # Runs on the server thread, so it must not touch bpy. Anything that needs Blender's data
    # has to be handed to the main thread, e.g. with bpy.app.timers.register.
    def handle_request(self, request_bytes):
        try:
            request_text = request_bytes.decode("iso-8859-1")
            lines = request_text.split("\r\n")

            request_line = lines[0]
            method, target, _ = request_line.split()

            if method != "GET":
                return self.http_response(405, b"Only GET supported")

            parsed = urlparse(target)
            path = parsed.path
            query = parse_qs(parsed.query)

            if path == "/":
                body = b"<h1>Hello from Python HTTP Server</h1>"
                return self.http_response(200, body, "text/html")

            if path == "/keyframes":
                keyframes = run_on_main_thread(lambda: export_keyframes.keyframes_to_json(bpy.context.scene), timeout=30)
                print(keyframes)
                # if keyframes.

                # props.
                # name = query.get("name", ["world"])[0]
                # body = f"Hello, {name}!".encode()
                return self.http_response(200, keyframes.encode("utf-8"), "application/json")

            return self.http_response(404, b"Page not found")

        except Exception:
            traceback.print_exc()   # import traceback
            return self.http_response(500, b"Internal server error")


    def serve(self, listener: socket.socket):
        print(f"Listening on http://{HOST}:{self.port}")

        with listener:
            while not self._stop.is_set():
                try:
                    client, _ = listener.accept()
                except socket.timeout:
                    continue
                except OSError:
                    # stop() closed the listener
                    break

                with client:
                    client.settimeout(5)

                    try:
                        request = client.recv(4096)
                        response = self.handle_request(request)
                        client.sendall(response)
                    except OSError:
                        # A client that hangs up or stalls shouldn't take the server down
                        pass

        print(f"Stopped listening on http://{HOST}:{self.port}")


# The add-on's one server, and why it last failed to start, for the UI to show
current: Server | None = None
last_error: str | None = None


# Re-importing the add-on's modules (e.g. run_fracture.py) loses track of the old Server, but its
# thread keeps the port. The thread still knows its server, so stop it through that.
def stop_stale_servers() -> None:
    for thread in threading.enumerate():
        stale = getattr(thread, "kinetic_forge_server", None)

        if stale is not None:
            stale.stop()


def start_server(port: int) -> None:
    global current, last_error

    stop_server()

    current = Server(port)
    try:
        current.start()
        last_error = None
    except OSError as error:
        current = None
        last_error = f"Couldn't use port {port}: {error.strerror}"
        print(f"Kinetic Forge: {last_error}")


def stop_server() -> None:
    global current

    if current:
        current.stop()
        current = None

    stop_stale_servers()
