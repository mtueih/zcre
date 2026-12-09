// PCRE2 reference dumper.
//
// Mirrors the output format of `tests/differential-tests/dump.zig` (the zcre capture dumper) so
// the two can be diffed line by line:
//
//   usage: pcre2_dump <search|full> <pattern> <input>
//   output: "OK <s0> <e0> <s1> <e1> ..." | "NO" | "ERR"
//
// Build: gcc -O2 -o tests/differential-tests/pcre2_dump tests/differential-tests/pcre2_dump.c -lpcre2-8
#define PCRE2_CODE_UNIT_WIDTH 8
#include <pcre2.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    if (argc < 4) {
        fprintf(stderr, "usage: pcre2_dump <search|full> <pattern> <input>\n");
        return 0;
    }
    const char *mode = argv[1];
    const char *pattern = argv[2];
    const char *input = argv[3];
    int full = (strcmp(mode, "full") == 0);

    int errcode;
    PCRE2_SIZE erroffset;
    uint32_t options = 0;
    if (full) options |= PCRE2_ANCHORED | PCRE2_ENDANCHORED;

    pcre2_code *re = pcre2_compile(
        (PCRE2_SPTR)pattern, PCRE2_ZERO_TERMINATED, options,
        &errcode, &erroffset, NULL);
    if (re == NULL) {
        printf("ERR\n");
        return 0;
    }

    pcre2_match_data *md = pcre2_match_data_create_from_pattern(re, NULL);
    PCRE2_SIZE len = strlen(input);
    int rc = pcre2_match(re, (PCRE2_SPTR)input, len, 0, 0, md, NULL);
    if (rc < 0) {
        printf("NO\n");
        pcre2_match_data_free(md);
        pcre2_code_free(re);
        return 0;
    }

    uint32_t capture_count = 0;
    pcre2_pattern_info(re, PCRE2_INFO_CAPTURECOUNT, &capture_count);
    PCRE2_SIZE *ov = pcre2_get_ovector_pointer(md);

    printf("OK");
    for (uint32_t i = 0; i <= capture_count; i++) {
        PCRE2_SIZE a = ov[2 * i];
        PCRE2_SIZE b = ov[2 * i + 1];
        if (a == PCRE2_UNSET || b == PCRE2_UNSET) {
            printf(" -1 -1");
        } else {
            printf(" %lld %lld", (long long)a, (long long)b);
        }
    }
    printf("\n");

    pcre2_match_data_free(md);
    pcre2_code_free(re);
    return 0;
}
