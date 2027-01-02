/*
 * Unit test for BridgeLinkHealthcheck: which address the probe asks, and what it makes of the answer.
 *
 * Run by test/image-test.sh on the HOST, like BridgeLinkHealthcheckParseTest, against a small server
 * in this process that answers as BridgeLink does, as a version with /api/health/ready or as an older
 * one without it. BL_HEALTH_MARKER must name a file this test may write and delete.
 */
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;
import java.io.IOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;

public class BridgeLinkHealthcheckReadyTest {

    static final String READY = "/api/health/ready";
    static final String STATUS = "/api/server/status";
    static final String VERSION = "/api/server/version";

    static int pass = 0, fail = 0;

    /** A BridgeLink as the probe sees it. */
    static final class FakeServer implements AutoCloseable {
        final List<String> asked = new CopyOnWriteArrayList<>();
        final ExecutorService threads = Executors.newCachedThreadPool();
        final HttpServer http;
        /** What Ready answers, or 404 for a version that does not have it. */
        volatile int ready = 200;
        volatile long readyDelayMs = 0;
        volatile int status = 0;
        volatile int version = 200;

        FakeServer() throws IOException {
            http = HttpServer.create(new InetSocketAddress(InetAddress.getByName("127.0.0.1"), 0), 0);
            http.setExecutor(threads);
            http.createContext("/", this::answer);
            http.start();
        }

        void answer(HttpExchange exchange) throws IOException {
            String path = exchange.getRequestURI().toString();
            asked.add(path);
            String accept = String.valueOf(exchange.getRequestHeaders().getFirst("Accept"));
            boolean anyType = accept.contains("*/*");
            boolean hasReady = path.equals(READY) && ready != 404;
            if (!hasReady && exchange.getRequestHeaders().getFirst("X-Requested-With") == null) {
                // The server's rule for every address but the new checks, an unknown one included
                send(exchange, 400, "All requests must have 'X-Requested-With' header");
            } else if (hasReady) {
                try {
                    Thread.sleep(readyDelayMs);
                } catch (InterruptedException e) {
                    return;
                }
                send(exchange, ready, ready == 200 ? "ready" : "not ready");
            } else if (path.equals(STATUS)) {
                boolean json = anyType || accept.contains("application/json");
                send(exchange, json ? 200 : 406, json ? "{\"int\":" + status + "}" : "");
            } else if (path.equals(VERSION)) {
                boolean text = anyType || accept.contains("text/plain");
                send(exchange, text ? version : 406, text ? "27.0.0" : "");
            } else {
                send(exchange, 404, "Not Found");
            }
        }

        static void send(HttpExchange exchange, int code, String body) throws IOException {
            byte[] bytes = body.getBytes(StandardCharsets.UTF_8);
            exchange.sendResponseHeaders(code, bytes.length == 0 ? -1 : bytes.length);
            exchange.getResponseBody().write(bytes);
            exchange.close();
        }

        @Override
        public void close() {
            http.stop(0);
            threads.shutdownNow();
        }
    }

    interface Case {
        void run(FakeServer server) throws Exception;
    }

    /** Runs one case on a fresh server, as a container that has never been ready. */
    static void test(String label, Case body) {
        try (FakeServer server = new FakeServer()) {
            Files.deleteIfExists(BridgeLinkHealthcheck.READY_MARKER);
            body.run(server);
            System.out.println("  PASS: " + label);
            pass++;
        } catch (Exception | AssertionError e) {
            System.out.println("  FAIL: " + label + ": " + e);
            fail++;
        }
    }

    /** One run of the probe: its answer, and exactly which addresses it asked. */
    static void expect(FakeServer server, boolean alwaysStatus, boolean healthy, String... addresses) {
        server.asked.clear();
        boolean got;
        String message;
        try {
            BridgeLinkHealthcheck.Verdict verdict = BridgeLinkHealthcheck.decide(
                    "http://127.0.0.1:" + server.http.getAddress().getPort(), alwaysStatus,
                    System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(BridgeLinkHealthcheck.BUDGET_MS));
            got = verdict.healthy;
            message = verdict.message;
        } catch (Exception e) {
            got = false;
            message = e.toString();
        }
        if (got != healthy) {
            throw new AssertionError("expected " + (healthy ? "healthy" : "unhealthy") + ", got: " + message);
        }
        if (!server.asked.equals(Arrays.asList(addresses))) {
            throw new AssertionError("expected it to ask " + Arrays.asList(addresses) + ", it asked " + server.asked);
        }
    }

    public static void main(String[] args) {
        if (System.getenv("BL_HEALTH_MARKER") == null) {
            System.out.println("  FAIL: set BL_HEALTH_MARKER to a file this test may write and delete");
            System.exit(1);
        }

        // ---- a server with Ready ----
        test("until the first success it follows Ready", server -> {
            server.ready = 503;
            expect(server, false, false, READY);
            expect(server, false, false, READY);
            server.ready = 200;
            expect(server, false, true, READY);
        });
        test("after the first success a database outage leaves the container healthy", server -> {
            expect(server, false, true, READY);
            server.ready = 503;
            expect(server, false, true, VERSION);
            server.version = 500;
            expect(server, false, false, VERSION);
        });
        test("with BL_HEALTH_ALWAYS_STATUS it follows Ready down and up again", server -> {
            expect(server, true, true, READY);
            server.ready = 503;
            expect(server, true, false, READY);
            expect(server, true, false, READY);
            server.ready = 200;
            expect(server, true, true, READY);
        });
        test("it waits for a Ready that takes 2 seconds", server -> {
            server.readyDelayMs = 2000;
            expect(server, false, true, READY);
        });
        test("a Ready that never answers is unhealthy before docker gives up at 5 seconds", server -> {
            server.readyDelayMs = 30_000;
            long start = System.nanoTime();
            expect(server, false, false, READY);
            long ms = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - start);
            if (ms >= 4000) throw new AssertionError("it took " + ms + " ms");
        });
        test("only a 404 means an older server", server -> {
            for (int code : new int[] { 400, 401, 406, 500 }) {
                server.ready = code;
                expect(server, false, false, READY);
            }
        });

        // ---- an older server ----
        test("on an older server it reads the status until the first success", server -> {
            server.ready = 404;
            for (int status : new int[] { 1, 2, 3 }) {
                server.status = status;
                expect(server, false, false, READY, STATUS);
            }
            server.status = 0;
            expect(server, false, true, READY, STATUS);
        });
        test("on an older server it asks the version after the first success", server -> {
            server.ready = 404;
            expect(server, false, true, READY, STATUS);
            server.status = 1;
            expect(server, false, true, VERSION);
        });
        test("on an older server BL_HEALTH_ALWAYS_STATUS keeps reading the status", server -> {
            server.ready = 404;
            expect(server, true, true, READY, STATUS);
            server.status = 1;
            expect(server, true, false, READY, STATUS);
        });

        System.out.printf("  healthcheck address cases: %d passed, %d failed%n", pass, fail);
        System.exit(fail == 0 ? 0 : 1);
    }
}
