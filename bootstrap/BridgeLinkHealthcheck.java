/*
 * BridgeLinkHealthcheck — container readiness probe for both BridgeLink images (IRT-2015).
 *
 * Backs the Dockerfile HEALTHCHECK instruction and the Helm chart's startup/readiness probes.
 * Deliberately a SEPARATE class from BridgeLinkBootstrap: the probe runs many times over a
 * container's life, and it must be structurally impossible for it to re-enter the bootstrap's
 * config templating. It is compiled by the same javac invocation and lands in the same directory.
 *
 * Why Java rather than curl: the hardened (DHI) runtime has no shell, no coreutils and no curl,
 * and no package manager to add them with. Adding a static HTTP client to that image would give
 * back the CVE surface the image exists to avoid. Both images already ship a JRE, so this costs
 * nothing at build time and no packages at runtime. The HEALTHCHECK uses JSON exec form, which
 * runs the command directly without /bin/sh.
 *
 * What it checks, and why the obvious check is wrong:
 *
 * BridgeLink starts its web server BEFORE the engine and before the initial channel deploy, so
 * port 8443 completes a TLS handshake and serves the web root throughout startup. A port or
 * web-root check therefore reports healthy during precisely the window a dependent container
 * (config loader, CLI script) must not run in. So the server has to be asked:
 *
 *   until the first success:  GET /api/health/ready    -- started, deployed, database reachable?
 *   after the first success:  GET /api/server/version  -- is the process still serving?
 *
 * Ready answers 200 or 503 within about 2 seconds, whatever the database does, and costs the server
 * nothing extra during an outage. The code alone is the answer.
 *
 * After the first success the container stops following the database, so an outage leaves docker
 * health green. That is how docker health is consumed: `depends_on: condition: service_healthy` is
 * a startup gate, and restarting BridgeLink does not bring its database back.
 *
 * Set BL_HEALTH_ALWAYS_STATUS=true to keep asking Ready, so that health follows the database down
 * and up again. The Helm chart sets it for a cluster, where an unready pod leaves the Service and
 * is not restarted.
 *
 * A BRIDGELINK VERSION WITHOUT READY answers 404 there, and is asked its status instead:
 *
 *   GET /api/server/status  ->  0 OK | 1 UNAVAILABLE | 2 ENGINE_STARTING | 3 INITIAL_DEPLOY
 *
 * Only status 0 means the database is reachable, the engine is running and the startup deploy has
 * finished. That call has a cost Ready does not have: it holds one web server thread per request,
 * permanently, whenever the database is unreachable, and a client-side timeout does not release it.
 * Measured: 20 requests with postgres stopped left 19 extra threads, still held after 90s idle,
 * while 20 requests to /version cost nothing. Asking the status only until the first success
 * confines those requests to a window in which the database was reachable when 8443 opened
 * (BridgeLink exits before it starts the web server if its connection retries are exhausted). A
 * database that dies between the port opening and status 0 still leaves this probe asking a blocked
 * address at the HEALTHCHECK interval, and on such a version BL_HEALTH_ALWAYS_STATUS=true does so
 * in every outage: about 240 threads an hour at the default interval.
 *
 * Three traps in the status endpoint, all confirmed against a live server:
 *   1. It ALWAYS returns HTTP 200, with the status in the body — even when UNAVAILABLE. So
 *      fail-on-non-2xx (curl -f, or a Kubernetes httpGet probe) passes while the engine is down.
 *      The body must be parsed; that is the whole reason this class exists.
 *   2. The body is NOT a bare integer. /server/status has no @Produces(TEXT_PLAIN) of its own, so
 *      it inherits the servlet interface's XML/JSON pair: "<int>0</int>" by default, or {"int":0}
 *      with Accept: application/json. Comparing the body to "0" never matches.
 *   3. X-Requested-With is required by default (server.api.require-requested-with). The filter is
 *      registered on /* ahead of any per-endpoint auth annotation, so the endpoint being anonymous
 *      (@DontCheckAuthorized) does not exempt it. Without the header: HTTP 400.
 */
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.security.SecureRandom;
import java.security.cert.X509Certificate;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import javax.net.ssl.HttpsURLConnection;
import javax.net.ssl.SSLContext;
import javax.net.ssl.TrustManager;
import javax.net.ssl.X509TrustManager;

public final class BridgeLinkHealthcheck {

    static final String HOME            = env("BL_HOME", "/opt/bridgelink");
    static final Path   PROPERTIES_FILE = Paths.get(HOME, "conf", "mirth.properties");
    static final String DEFAULT_PORT    = "8443";
    static final String READY_PATH      = "/api/health/ready";
    static final String STATUS_PATH     = "/api/server/status";
    static final String VERSION_PATH    = "/api/server/version";

    /* Accept follows the PATH, not preference: these endpoints publish different media types and
     * the server answers 406 for the wrong one. /status is XML or JSON and 406s on text/plain;
     * /version is text/plain and 406s on application/json. Sending one header for both silently broke
     * the whole phase after the first success (measured: HTTP 406 on every probe once the marker was
     * written), so keep these paired with their paths. */
    static final String READY_ACCEPT    = "text/plain, */*";
    static final String STATUS_ACCEPT   = "application/json";
    static final String VERSION_ACCEPT  = "text/plain, */*";

    /* Marker for "this container has been ready at least once". Container-local and deliberately
     * not on a mounted volume: a restarted container must re-prove readiness from scratch, and a
     * volume shared between containers would let one satisfy another's startup gate. /tmp is
     * writable in both images (the bootstrap already creates temp files there). */
    static final Path READY_MARKER = Paths.get(env("BL_HEALTH_MARKER", "/tmp/.bridgelink-was-ready"));

    static final boolean ALWAYS_STATUS = "true".equalsIgnoreCase(System.getenv("BL_HEALTH_ALWAYS_STATUS"));

    /* One overall budget, enforced end to end, so the probe reports a decision rather than being
     * killed mid-flight by the HEALTHCHECK --timeout=5s / probes' timeoutSeconds: 5.
     *
     * It has to be a single deadline rather than a per-phase timeout. setConnectTimeout and
     * setReadTimeout are independent, and setReadTimeout applies per read() call, so a server that
     * accepts the connection and then trickles bytes can hold a naive probe open for
     * connect + (reads x timeout) — well past 5s, at which point docker records ITS kill message
     * and the probe's own reason is lost.
     *
     * One deadline covers every request of a run. A read already in flight cannot be shortened, so a
     * read can overshoot the deadline by up to its own limit, and Ready's is long enough to break
     * docker's 5s. So a last resort stands behind it: HALT_MS after main starts, the process says so
     * and ends, whatever it is waiting for. Worst case ~= 0.5 (JVM startup, more on a loaded node)
     * + 4.0 = 4.5s. */
    static final int BUDGET_MS = 3000;

    static final int HALT_MS = 4000;

    /* Per-read ceiling for Ready, which takes up to 2s to answer when the database hangs. */
    static final int READY_READ_MS = 2500;

    /* Per-read ceiling for the other addresses. On loopback a 9-byte body needs microseconds; 1s is
     * already pathological. */
    static final int READ_SLICE_MS = 1000;

    /* Bounds the read on a server that answers the socket but streams nothing useful. The real
     * body is 9 bytes; anything remotely this large is already a bug. */
    static final int MAX_BODY_BYTES = 8192;

    static final int STATUS_OK = 0;

    /* The address being asked, for the lines that report no answer. */
    private static volatile String asking = "";

    /** What one run decided, and the line that says why. */
    static final class Verdict {
        final boolean healthy; final String message;
        private Verdict(boolean healthy, String message) { this.healthy = healthy; this.message = message; }

        static Verdict healthy(String url, String reason) {
            return new Verdict(true, "healthy: " + url + " -> " + reason);
        }

        static Verdict unhealthy(String url, String reason, String body) {
            return new Verdict(false, "unhealthy: " + url + " -> " + reason
                    + (body != null && !body.isEmpty() ? " [body: " + trim(body) + "]" : ""));
        }
    }

    public static void main(String[] args) {
        // A pinned BL_HEALTH_URL is always read as a status address. Choosing between addresses makes
        // no sense for a fixed one: judged by its HTTP code alone, a pinned status address would read
        // as healthy while UNAVAILABLE. If you pin the URL, you own which endpoint it is.
        String pinned = System.getenv("BL_HEALTH_URL");
        asking = isSet(pinned) ? pinned : serverAddress();
        haltAfterLimit();

        Verdict verdict;
        try {
            long deadline = System.nanoTime() + BUDGET_MS * 1_000_000L;
            verdict = isSet(pinned) ? decideByStatus(pinned, deadline)
                    : decide(serverAddress(), ALWAYS_STATUS, deadline);
        } catch (Exception e) {
            // Connection refused / TLS failure / timeout: not yet listening, or wedged.
            verdict = Verdict.unhealthy(asking, e.getClass().getSimpleName() + ": " + e.getMessage(), null);
        }
        // Docker keeps this line in .State.Health, healthy or not
        System.out.println(verdict.message);
        System.exit(verdict.healthy ? 0 : 1);
    }

    /** Ends the process with a reason of its own before docker ends it without one. See BUDGET_MS. */
    private static void haltAfterLimit() {
        Thread thread = new Thread(() -> {
            try {
                Thread.sleep(HALT_MS);
            } catch (InterruptedException e) {
                return;
            }
            System.out.println("unhealthy: " + asking + " -> no answer within " + HALT_MS / 1000 + " s");
            System.out.flush();
            // halt, not exit: exit could wait for whatever is stuck
            Runtime.getRuntime().halt(1);
        }, "healthcheck-limit");
        thread.setDaemon(true);
        thread.start();
    }

    /**
     * Asks the server at {@code base}, such as https://127.0.0.1:8443, in the order the header comment
     * gives. All requests share the deadline, a System.nanoTime() value. Throws when nothing answers.
     */
    static Verdict decide(String base, boolean alwaysStatus, long deadline) throws Exception {
        if (!alwaysStatus && wasReady()) {
            String url = base + VERSION_PATH;
            // /version is a static in-memory value, so a 200 is the whole signal. Nothing to parse,
            // and nothing that can touch the database.
            Response resp = get(url, VERSION_ACCEPT, deadline, READ_SLICE_MS);
            return resp.code == 200
                    ? Verdict.healthy(url, "HTTP 200 (serving; the database is not re-checked after the"
                            + " first success, see BL_HEALTH_ALWAYS_STATUS)")
                    : Verdict.unhealthy(url, "HTTP " + resp.code + " (expected 200)", resp.body);
        }

        String url = base + READY_PATH;
        Response resp = get(url, READY_ACCEPT, deadline, READY_READ_MS);
        if (resp.code == 200) {
            markReady();
            return Verdict.healthy(url, "HTTP 200 (ready)");
        }
        if (resp.code == 404) {
            return decideByStatus(base + STATUS_PATH, deadline);
        }
        return Verdict.unhealthy(url, "HTTP " + resp.code + " (expected 200)", resp.body);
    }

    /** For a BridgeLink version without Ready, and for a pinned BL_HEALTH_URL. */
    static Verdict decideByStatus(String url, long deadline) throws Exception {
        Response resp = get(url, STATUS_ACCEPT, deadline, READ_SLICE_MS);
        if (resp.code != 200) {
            return Verdict.unhealthy(url, "HTTP " + resp.code + " (expected 200)", resp.body);
        }
        Integer status = parseStatus(resp.body);
        if (status == null) {
            return Verdict.unhealthy(url, "could not parse a status code from the response body", resp.body);
        }
        if (status != STATUS_OK) {
            return Verdict.unhealthy(url, "server status " + status + " (" + describe(status) + "), not 0 (OK)", resp.body);
        }
        markReady();
        return Verdict.healthy(url, "status 0 (OK)");
    }

    static boolean wasReady() {
        try {
            return Files.isRegularFile(READY_MARKER);
        } catch (Exception e) {
            // Unreadable marker: ask whether the server is ready, which is never wrong, only stricter.
            return false;
        }
    }

    static void markReady() {
        try {
            Files.writeString(READY_MARKER, "ready\n", StandardCharsets.ISO_8859_1);
        } catch (Exception e) {
            // Non-fatal: the probe still reported the right answer, it just cannot remember it, so
            // the next run asks whether the server is ready again. Say so rather than failing silently.
            System.out.println("note: could not write " + READY_MARKER + " (" + e + "), so this"
                    + " container keeps following its database, and on a BridgeLink version without "
                    + READY_PATH + " each check during a database outage holds a server thread");
        }
    }

    static String describe(int status) {
        switch (status) {
            case 0:  return "OK";
            case 1:  return "UNAVAILABLE — database or engine not running";
            case 2:  return "ENGINE_STARTING";
            case 3:  return "INITIAL_DEPLOY";
            default: return "unrecognized";
        }
    }

    // ---- target ---------------------------------------------------------------------------------

    /**
     * Tracks https.port out of mirth.properties, since MP_HTTPS_PORT can move it and a hardcoded 8443
     * would probe a closed port forever. BL_HEALTH_URL replaces this (http, another host, or a
     * non-default context path); see main().
     */
    static String serverAddress() {
        return "https://127.0.0.1:" + readProperty("https.port", DEFAULT_PORT);
    }

    /**
     * Line-based lookup rather than java.util.Properties.load, matching how BridgeLinkBootstrap
     * writes the file ("key = value"), and ISO-8859-1 for the same reason it uses that charset:
     * every byte sequence is valid in it, so a Latin-1 customer file cannot make the probe throw.
     */
    static String readProperty(String key, String dflt) {
        try {
            if (!Files.isRegularFile(PROPERTIES_FILE)) return dflt;
            for (String line : Files.readAllLines(PROPERTIES_FILE, StandardCharsets.ISO_8859_1)) {
                String s = line.strip();
                if (s.startsWith("#")) continue;
                int eq = s.indexOf('=');
                if (eq < 0) continue;
                if (s.substring(0, eq).strip().equals(key)) {
                    String value = s.substring(eq + 1).strip();
                    if (!value.isEmpty()) return value;
                }
            }
        } catch (Exception ignored) {
            // An unreadable properties file is not itself a health verdict — fall back and probe.
        }
        return dflt;
    }

    // ---- request --------------------------------------------------------------------------------

    static final class Response {
        final int code; final String body;
        Response(int code, String body) { this.code = code; this.body = body; }
    }

    /**
     * HttpsURLConnection, not a hand-rolled SSLSocket + HTTP/1.1 request. Hand-rolling means owning
     * status-line parsing, header/body separation, de-chunking and Connection: close — HTTP/1.1
     * defaults to keep-alive, so a naive read-to-EOF blocks until the socket timeout on every
     * single probe. HttpURLConnection is in java.base and handles all of it.
     *
     * Certificate and hostname verification are disabled for a LOOPBACK target only — see
     * skipVerification(). setHostnameVerifier is the reason this is HttpsURLConnection rather than
     * java.net.http.HttpClient, whose hostname check cannot be disabled through an SSLContext (see
     * the note on ALLOW_INSECURE in BridgeLinkBootstrap).
     */
    static Response get(String url, String accept, long deadline, int readLimitMs) throws Exception {
        asking = url;
        URL target = new URL(url);
        HttpURLConnection conn = (HttpURLConnection) target.openConnection();
        if (conn instanceof HttpsURLConnection) {
            // Verification is disabled only for a loopback target. See skipVerification().
            if (skipVerification(target)) {
                HttpsURLConnection https = (HttpsURLConnection) conn;
                https.setSSLSocketFactory(insecureSslContext().getSocketFactory());
                https.setHostnameVerifier((hostname, session) -> true);
            }
        }
        conn.setRequestMethod("GET");
        conn.setConnectTimeout(remainingMs(deadline));
        conn.setReadTimeout(Math.min(remainingMs(deadline), readLimitMs));
        conn.setInstanceFollowRedirects(false);
        // Required by default, and 400 without it: see trap 3 in the header comment. Ready does not
        // need it, but a version without Ready would then answer 400 there rather than 404.
        conn.setRequestProperty("X-Requested-With", "bridgelink-healthcheck");
        // Must match the endpoint: see READY_ACCEPT, STATUS_ACCEPT and VERSION_ACCEPT. Not a preference: the wrong
        // media type here is a 406, not a fallback.
        conn.setRequestProperty("Accept", accept);
        try {
            int code = conn.getResponseCode();
            // Read the error stream on a non-2xx: the body is what says why.
            InputStream in = code >= 400 ? conn.getErrorStream() : conn.getInputStream();
            return new Response(code, in == null ? "" : read(in, deadline));
        } finally {
            conn.disconnect();
        }
    }

    /** Milliseconds left in the budget, floored at 1 — 0 would mean "no timeout" to the JDK. */
    static int remainingMs(long deadline) {
        long ms = (deadline - System.nanoTime()) / 1_000_000L;
        return ms < 1 ? 1 : (int) Math.min(ms, BUDGET_MS);
    }

    static String read(InputStream in, long deadline) throws IOException {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        byte[] buf = new byte[1024];
        int n;
        // Stop on the shared deadline as well as the size cap: setReadTimeout bounds each read(),
        // not the sequence of them, so a trickling server would otherwise outlive the budget.
        while (out.size() < MAX_BODY_BYTES
                && System.nanoTime() < deadline
                && (n = in.read(buf)) > 0) {
            out.write(buf, 0, n);
        }
        return out.toString(StandardCharsets.UTF_8);
    }

    /**
     * Skip TLS verification only where doing so cannot be attacked: a loopback address, where the
     * peer is this container's own server presenting its own self-signed keystore (whose CN is
     * never 127.0.0.1, which is why plain verification cannot work).
     *
     * BL_HEALTH_URL can name another host, and there verification must stay ON by default: a probe
     * that trusts anything on a shared network lets anyone on the path forge the health verdict —
     * holding a dead node "healthy" under Swarm, or forcing restarts. BL_HEALTH_INSECURE=true is
     * the explicit opt-out for an operator who knowingly points this at a self-signed non-local
     * endpoint.
     */
    static boolean skipVerification(URL target) {
        if ("true".equalsIgnoreCase(System.getenv("BL_HEALTH_INSECURE"))) return true;
        String host = target.getHost();
        if (host == null) return false;
        String h = host.toLowerCase();
        if (h.startsWith("[") && h.endsWith("]")) h = h.substring(1, h.length() - 1);  // [::1]
        // Literal dotted quad only. `startsWith("127.")` would accept the DNS name
        // "127.evil.example.com", which resolves wherever its owner likes — so verification would be
        // silently disabled on a non-loopback connection.
        return h.equals("localhost") || h.equals("::1") || h.matches("127(\\.\\d{1,3}){3}");
    }

    // ---- parsing --------------------------------------------------------------------------------

    /**
     * Handles both shapes this endpoint can return — {"int":0} and <int>0</int> — by matching the
     * integer against the key/tag rather than grabbing the first digits in the response. A
     * first-integer-wins scan would happily read a chunk-size prefix or an HTML error page's
     * status number as a health verdict.
     */
    static final Pattern JSON_INT = Pattern.compile("\"int\"\\s*:\\s*(-?\\d+)");
    static final Pattern XML_INT  = Pattern.compile("<int>\\s*(-?\\d+)\\s*</int>");

    static Integer parseStatus(String body) {
        if (body == null) return null;
        for (Pattern p : new Pattern[] { JSON_INT, XML_INT }) {
            Matcher m = p.matcher(body);
            if (m.find()) {
                try {
                    return Integer.valueOf(m.group(1));
                } catch (NumberFormatException ignored) {
                    // Matched the shape but not a valid int — keep trying the other shape.
                }
            }
        }
        return null;
    }

    // ---- helpers --------------------------------------------------------------------------------

    static SSLContext insecureSslContext() throws Exception {
        TrustManager[] trustAll = { new X509TrustManager() {
            public void checkClientTrusted(X509Certificate[] c, String a) {}
            public void checkServerTrusted(X509Certificate[] c, String a) {}
            public X509Certificate[] getAcceptedIssuers() { return new X509Certificate[0]; }
        }};
        SSLContext ctx = SSLContext.getInstance("TLS");
        ctx.init(null, trustAll, new SecureRandom());
        return ctx;
    }

    static String trim(String s) {
        String one = s.replaceAll("\\s+", " ").strip();
        return one.length() > 200 ? one.substring(0, 200) + "..." : one;
    }

    static boolean isSet(String s) { return s != null && !s.isEmpty(); }

    static String env(String name, String dflt) {
        String v = System.getenv(name);
        return isSet(v) ? v : dflt;
    }

    private BridgeLinkHealthcheck() {}
}
