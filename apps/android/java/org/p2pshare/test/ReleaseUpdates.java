package org.p2pshare.test;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import javax.net.ssl.HttpsURLConnection;

final class ReleaseUpdates {
    private static final String LATEST_MANIFEST =
        "https://github.com/ruthraillu/P2PShare/releases/latest/download/latest.json";
    private static final String API =
        "https://api.github.com/repos/ruthraillu/P2PShare/releases/latest";
    private static final int MAX_METADATA = 256 * 1024;
    private static final int MAX_REDIRECTS = 5;

    private ReleaseUpdates() {}

    static boolean isAllowedGithubRedirect(URL url) {
        if (url == null || !"https".equalsIgnoreCase(url.getProtocol())) {
            return false;
        }
        String host = url.getHost();
        if (host == null) {
            return false;
        }
        String lower = host.toLowerCase(java.util.Locale.ROOT);
        return "github.com".equals(lower) || lower.endsWith(".githubusercontent.com");
    }

    static String fetchLatest() throws IOException {
        try {
            String manifest = fetch(LATEST_MANIFEST, true, "application/json");
            if (manifest != null) {
                return manifest;
            }
        } catch (IOException ignored) {
            // Fall back to the GitHub API when latest.json is missing or CDN fetch fails.
        }
        return fetch(API, false, "application/vnd.github+json");
    }

    private static String fetch(String startUrl, boolean allowGithubRedirects, String accept)
            throws IOException {
        URL url = new URL(startUrl);
        for (int hop = 0; hop <= MAX_REDIRECTS; hop++) {
            HttpsURLConnection connection = (HttpsURLConnection) url.openConnection();
            try {
                connection.setConnectTimeout(8000);
                connection.setReadTimeout(8000);
                connection.setInstanceFollowRedirects(false);
                connection.setRequestProperty("Accept", accept);
                connection.setRequestProperty("User-Agent", "P2PShare-Android");
                int code = connection.getResponseCode();
                if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308) {
                    if (!allowGithubRedirects) {
                        return null;
                    }
                    String location = connection.getHeaderField("Location");
                    if (location == null || location.isEmpty()) {
                        return null;
                    }
                    URL next = new URL(url, location);
                    if (!isAllowedGithubRedirect(next)) {
                        return null;
                    }
                    url = next;
                    continue;
                }
                if (code != 200) {
                    return null;
                }
                try (InputStream input = connection.getInputStream()) {
                    ByteArrayOutputStream output = new ByteArrayOutputStream();
                    byte[] buffer = new byte[8192];
                    int count;
                    while ((count = input.read(buffer)) != -1) {
                        if (output.size() + count > MAX_METADATA) {
                            throw new IOException("Update metadata exceeded its limit");
                        }
                        output.write(buffer, 0, count);
                    }
                    return new String(output.toByteArray(), StandardCharsets.UTF_8);
                }
            } finally {
                connection.disconnect();
            }
        }
        return null;
    }
}
