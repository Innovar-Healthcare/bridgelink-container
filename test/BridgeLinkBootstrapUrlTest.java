import java.nio.file.Files;
import java.nio.file.Path;

/*
 * Table-driven unit test for BridgeLinkBootstrap.printableUrl, which trims a download link before it
 * is printed. A private link carries a password before the host or a signature in its query string,
 * and a container log is read by more people than the link was given to.
 *
 * Run by test/image-test.sh on the HOST, like BridgeLinkHealthcheckParseTest, with the path of
 * printed-links.txt as its argument. That table is shared with the standard image's copy of the rule.
 * The container checks in image-test.sh show that no log line holds a private part; the table has the
 * odd links those do not make, a malformed one above all: it must be trimmed too, and must not throw.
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

    public static void main(String[] args) throws Exception {
        for (String line : Files.readAllLines(Path.of(args[0]))) {
            if (line.isEmpty() || line.startsWith("#")) continue;
            String[] field = line.split("\\|", -1);   // -1 keeps the empty link's empty fields
            expect(field[0], field[1], field[2]);
        }

        System.out.printf("  printed link cases: %d passed, %d failed%n", pass, fail);
        System.exit(pass > 0 && fail == 0 ? 0 : 1);   // no cases read is a failure too
    }
}
