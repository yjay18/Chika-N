#ifndef CHIKA_PLAYER_H
#define CHIKA_PLAYER_H
#include <stddef.h>
#include <stdint.h>

// Register once before opening sources. The table is copied; callbacks and context must
// remain valid for the process lifetime and support concurrent calls on player threads.
// Input strings are borrowed UTF-8 for the call. Return malloc-owned UTF-8 or NULL on
// failure. The player copies and frees it. Successful void commands return an empty string.
// solve_challenge returns site cookies as "name=value; name2=value2".
// webview_command receives a unique handle and JSON arguments:
// create/destroy/wait/cookies: null
// load: {url,method,headers:[[name,value]],body:[byte] or null}
// html: {html,url}; eval: {script,async}; script: {script,end,main}
// deleteCookie: {name,value,domain}, or null to delete all.
// cookies returns a JSON array; eval returns the result as plain text.
typedef struct ChikaHost {
    void *context;
    char *(*solve_challenge)(void *context, const char *url, const char *user_agent);
    char *(*webview_command)(void *context, uint64_t handle, const char *command, const char *json);
} ChikaHost;
void chika_set_host(const ChikaHost *host);

typedef struct ChikaSource ChikaSource;
// Strings are UTF-8. Free returned strings and errors with chika_string_free.
// Failure returns NULL and sets *error when error is supplied.
// Keep the handle alive until all calls finish. Progress callbacks must not reenter the handle.
ChikaSource *chika_source_open(const char *aix_path, char **error);
/* Open with a JSON object of saved overrides, applied before start. NULL means no overrides. */
ChikaSource *chika_source_open_with_settings(const char *path, const char *values, char **error);
/* JSON results: settings array, null on successful set/notify, boolean for web login,
   session object or null (rejected) for basic login. Cookie input is a string-to-string object.
   Free returned strings with chika_string_free. */
char *chika_source_settings(ChikaSource *source, char **error);
char *chika_source_set_setting(ChikaSource *source, const char *key, const char *value, char **error);
char *chika_source_notify(ChikaSource *source, const char *notification, char **error);
char *chika_source_web_login(ChikaSource *source, const char *key, const char *cookies, char **error);
char *chika_source_basic_login(ChikaSource *source, const char *key, const char *username, const char *password, char **error);
void chika_source_free(ChikaSource *source);
char *chika_source_info(ChikaSource *s, char **error);
char *chika_source_search(ChikaSource *s, const char *query, int32_t page, char **error);
char *chika_source_listing(ChikaSource *s, const char *listing_json, int32_t page, char **error);
char *chika_source_home(ChikaSource *s, char **error);
char *chika_source_manga(ChikaSource *s, const char *manga_json, char **error);
uint8_t *chika_source_image(ChikaSource *s, const char *url, size_t *len, char **error);
void chika_bytes_free(uint8_t *bytes, size_t len);
char *chika_source_download(ChikaSource *s, const char *manga_json, const char *chapter_json,
    const char *out_dir, void (*progress)(void *, int32_t, int32_t), void *ctx, char **error);
char *chika_store_build(const char *input_json, char **error);
char *chika_anilist_lookup(const char *cache_path, const char *titles_json, char **error);
char *chika_store_match(const char *names_json, const char *page_json, char **error);
void chika_string_free(char *s);
#endif
