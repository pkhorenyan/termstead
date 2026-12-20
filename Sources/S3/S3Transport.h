#include <curl/curl.h>
#include <string.h>

typedef struct {
    FILE *file;
    size_t remaining;
} TSPart;

static inline size_t ts_s3_read(char *buffer, size_t size, size_t count, void *context) {
    TSPart *part = context;
    if (!part->remaining) return 0;
    size_t requested = size * count;
    if (requested > part->remaining) requested = part->remaining;
    size_t n = fread(buffer, 1, requested, part->file);
    if (!n) return CURL_READFUNC_ABORT;
    part->remaining -= n;
    return n;
}

// Swift cannot call curl_easy_setopt's variadic ABI. Use the system libcurl
// for byte-exact object bodies (including gzip) and SSH's private Unix socket.
// Never let a proxy, redirect or automatic decoding change a signed request.
static inline CURLcode ts_s3_perform(CURL *curl, const char *url, const char *method,
                                     const char *socket, struct curl_slist *headers,
                                     const void *body, size_t length, FILE *file,
                                     curl_write_callback receive, curl_write_callback header,
                                     curl_xferinfo_callback progress, void *context, long *status) {
#define TS_OPT(option, value) do { CURLcode rc = curl_easy_setopt(curl, option, value); if (rc) return rc; } while (0)
    TS_OPT(CURLOPT_NOSIGNAL, 1L);
    TS_OPT(CURLOPT_URL, url);
    TS_OPT(CURLOPT_PROXY, "");
    if (socket) TS_OPT(CURLOPT_UNIX_SOCKET_PATH, socket);
    TS_OPT(CURLOPT_PATH_AS_IS, 1L);
    TS_OPT(CURLOPT_CONNECTTIMEOUT, 30L);
    TS_OPT(CURLOPT_LOW_SPEED_LIMIT, 1L);
    TS_OPT(CURLOPT_LOW_SPEED_TIME, 90L);
    TS_OPT(CURLOPT_HTTPHEADER, headers);
    TS_OPT(CURLOPT_HTTP_CONTENT_DECODING, 0L);
    TS_OPT(CURLOPT_CUSTOMREQUEST, method);
    if (!strcmp(method, "HEAD")) TS_OPT(CURLOPT_NOBODY, 1L);
    TSPart part = {file, length};
    if (file) {
        TS_OPT(CURLOPT_UPLOAD, 1L);
        TS_OPT(CURLOPT_READFUNCTION, ts_s3_read);
        TS_OPT(CURLOPT_READDATA, &part);
        TS_OPT(CURLOPT_INFILESIZE_LARGE, (curl_off_t)length);
    } else if (!strcmp(method, "PUT") || !strcmp(method, "POST")) {
        TS_OPT(CURLOPT_POSTFIELDSIZE_LARGE, (curl_off_t)length);
        TS_OPT(CURLOPT_POSTFIELDS, body ? body : "");
    }
    TS_OPT(CURLOPT_WRITEFUNCTION, receive);
    TS_OPT(CURLOPT_WRITEDATA, context);
    TS_OPT(CURLOPT_HEADERFUNCTION, header);
    TS_OPT(CURLOPT_HEADERDATA, context);
    TS_OPT(CURLOPT_XFERINFOFUNCTION, progress);
    TS_OPT(CURLOPT_XFERINFODATA, context);
    TS_OPT(CURLOPT_NOPROGRESS, 0L);
#undef TS_OPT
    CURLcode result = curl_easy_perform(curl);
    curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, status);
    return result;
}
