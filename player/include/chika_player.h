#ifndef CHIKA_PLAYER_H
#define CHIKA_PLAYER_H
#include <stddef.h>
#include <stdint.h>

typedef struct ChikaSource ChikaSource;
// Strings are UTF-8. Free returned strings and errors with chika_string_free.
// Failure returns NULL and sets *error when error is supplied.
// Keep the handle alive until all calls finish. Progress callbacks must not reenter the handle.
ChikaSource *chika_source_open(const char *aix_path, char **error);
void chika_source_free(ChikaSource *source);
char *chika_source_info(ChikaSource *s, char **error);
char *chika_source_search(ChikaSource *s, const char *query, int32_t page, char **error);
char *chika_source_listing(ChikaSource *s, const char *listing_json, int32_t page, char **error);
char *chika_source_manga(ChikaSource *s, const char *manga_json, char **error);
uint8_t *chika_source_image(ChikaSource *s, const char *url, size_t *len, char **error);
void chika_bytes_free(uint8_t *bytes, size_t len);
char *chika_source_download(ChikaSource *s, const char *manga_json, const char *chapter_json,
    const char *out_dir, void (*progress)(void *, int32_t, int32_t), void *ctx, char **error);
void chika_string_free(char *s);
#endif
