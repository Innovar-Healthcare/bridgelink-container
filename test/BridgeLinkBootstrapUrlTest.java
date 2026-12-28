/*
 * Table-driven unit test for BridgeLinkBootstrap.printableUrl, which trims a download link before it
 * is printed. A private link carries a password before the host or a signature in its query string,
 * and a container log is read by more people than the link was given to.
 *
 * Run by test/image-test.sh on the HOST, like BridgeLinkHealthcheckParseTest. The container checks
 * there show that no log line holds a private part; the cases here are the odd links those do not
 * make, a malformed one above all: it must be trimmed too, and must not throw.
 */
public class BridgeLinkBootstrapUrlTest {

    static int pass = 0, fail = 0;

    static void expect(String label, String url, String want) {
        String got;
        try {
            got = BridgeLinkBootstrap.printableUrl(url);
        } catch (RuntimeException e) {
            got = "threw " + e;
        }
        boolean ok = want.equals(got);
        System.out.printf("  %s: print %-28s -> %s (expected %s)%n", ok ? "PASS" : "FAIL", label, got, want);
        if (ok) pass++; else fail++;
    }

    public static void main(String[] args) {
        expect("plain link",            "https://files.example/a/b.zip", "https://files.example/a/b.zip");
        expect("port kept",             "http://files.example:8080/b.zip", "http://files.example:8080/b.zip");
        expect("query",                 "https://files.example/b.zip?X-Sig=abc&X-Exp=1", "https://files.example/b.zip");
        expect("fragment",              "https://files.example/b.zip#token=abc", "https://files.example/b.zip");
        expect("fragment before query", "https://files.example/b.zip#a?b", "https://files.example/b.zip");
        expect("user and password",     "https://me:secret@files.example/b.zip", "https://files.example/b.zip");
        expect("user only",             "https://token@files.example/b.zip", "https://files.example/b.zip");
        expect("user, password, query", "https://me:secret@files.example:8443/b.zip?s=1", "https://files.example:8443/b.zip");
        expect("@ in the password",     "https://me:se@cret@files.example/b.zip", "https://files.example/b.zip");
        // An @ after the host is part of the path, not a user part.
        expect("@ in the path",         "https://files.example/a@b/c.zip", "https://files.example/a@b/c.zip");
        expect("@ in the query",        "https://files.example/b.zip?to=me@x", "https://files.example/b.zip");
        expect("no path",               "https://me:secret@files.example?s=1", "https://files.example");

        // java.net.URI refuses each of these, so trimming must not depend on parsing the link.
        expect("space in the host",     "https://me:secret@files example/b.zip?s=1", "https://files example/b.zip");
        expect("bad escape",            "https://me:secret@files.example/%zz.zip?s=1", "https://files.example/%zz.zip");
        expect("no scheme",             "me:secret@files.example/b.zip?s=1", "files.example/b.zip");
        expect("no scheme, one later",  "me:secret@files.example/go/http://x", "files.example/go/http://x");
        expect("empty",                 "", "");

        // A raw / ? or # in the password: the host cannot be told from the password, so neither shows.
        expect("/ in the password",     "https://me:se/cret@files.example/b.zip", "https://(hidden)");
        expect("? in the password",     "https://me:se?cret@files.example/b.zip", "https://(hidden)");
        expect("# in the password",     "https://me:se#cret@files.example/b.zip", "https://(hidden)");
        expect("@ and / in it",         "https://me:s@e/cret@files.example/b.zip", "https://(hidden)");
        expect("digits and / in it",    "https://me:12/34@files.example/b.zip", "https://(hidden)");

        System.out.printf("  printed link cases: %d passed, %d failed%n", pass, fail);
        System.exit(fail == 0 ? 0 : 1);
    }
}
