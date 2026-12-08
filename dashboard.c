#include <ncurses.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <string.h>
#include <stdbool.h>
#include <stddef.h>

#ifndef NULL
#define NULL ((void*)0)
#endif

#define REFRESH_SEC 5

/* Run a shell command and return output (must be freed) */
static char* run_cmd(const char *cmd) {
    FILE *fp = popen(cmd, "r");
    if (!fp) return NULL;
    char buf[4096];
    size_t len = 0;
    char *result = malloc(4096);
    if (!result) {
        pclose(fp);
        return NULL;
    }
    result[0] = '\0';
    while (fgets(buf, sizeof(buf), fp)) {
        if (strlen(result) + strlen(buf) >= 4095) break;
        strcat(result, buf);
    }
    pclose(fp);
    /* Trim trailing newline */
    len = strlen(result);
    while (len > 0 && (result[len-1] == '\n' || result[len-1] == '\r'))
        result[--len] = '\0';
    return result;
}

static bool check_stream(void) {
    char *out = run_cmd("pgrep -f stream_gvusb2.sh");
    bool live = out && out[0] != '\0';
    free(out);
    return live;
}

static bool check_internet(void) {
    int ret = system("ping -c 1 -W 2 1.1.1.1 >/dev/null 2>&1");
    return ret == 0;
}

static bool check_dns(void) {
    /* same test as internet for now */
    return check_internet();
}

static char* check_interfaces(void) {
    return run_cmd("ip -brief addr");
}

int main(void) {
    /* NCurses init */
    initscr();
    start_color();
    use_default_colors();
    cbreak();
    noecho();
    keypad(stdscr, TRUE);
    curs_set(0);
    timeout(0);

    /* Define color pairs */
    init_pair(1, COLOR_RED, COLOR_BLACK);      /* stream: red on black */
    init_pair(2, COLOR_WHITE, COLOR_GREEN);    /* online / ok */
    init_pair(3, COLOR_WHITE, COLOR_BLUE);     /* offline / fail */
    init_pair(4, COLOR_WHITE, COLOR_CYAN);     /* network (placeholder) */

    int max_y, max_x;
    getmaxyx(stdscr, max_y, max_x);
    int half_y = max_y / 2;
    int half_x = max_x / 2;

    WINDOW *topL = newwin(half_y, half_x, 0, 0);
    WINDOW *topR = newwin(half_y, max_x - half_x, 0, half_x);
    WINDOW *botL = newwin(max_y - half_y, half_x, half_y, 0);
    WINDOW *botR = newwin(max_y - half_y, max_x - half_x, half_y, half_x);

    for (;;) {
        int ch = getch();
        if (ch == 'q' || ch == 'Q') break;

        /* Fetch data */
        bool stream = check_stream();
        bool internet = check_internet();
        bool dns = check_dns();
        char *net = check_interfaces();

        /* --- Top Left: Stream --- */
        wbkgd(topL, COLOR_PAIR(1));
        werase(topL);
        box(topL, 0, 0);
        mvwprintw(topL, 1, 2, "STREAM");
        if (stream)
            mvwprintw(topL, 2, 2, "LIVE 🔴");
        else
            mvwprintw(topL, 2, 2, "IDLE");
        mvwprintw(topL, 3, 2, "pgrep stream_gvusb2.sh");
        wrefresh(topL);

        /* --- Top Right: Internet --- */
        int inet_pair = internet ? 2 : 3;
        wbkgd(topR, COLOR_PAIR(inet_pair));
        werase(topR);
        box(topR, 0, 0);
        mvwprintw(topR, 1, 2, "INTERNET");
        mvwprintw(topR, 2, 2, internet ? "ONLINE" : "OFFLINE");
        mvwprintw(topR, 3, 2, "ping 1.1.1.1");
        wrefresh(topR);

        /* --- Bottom Left: DNS --- */
        int dns_pair = dns ? 2 : 3;
        wbkgd(botL, COLOR_PAIR(dns_pair));
        werase(botL);
        box(botL, 0, 0);
        mvwprintw(botL, 1, 2, "DNS");
        mvwprintw(botL, 2, 2, dns ? "OK" : "FAIL");
        mvwprintw(botL, 3, 2, "ping 1.1.1.1");
        wrefresh(botL);

        /* --- Bottom Right: Network Interfaces --- */
        wbkgd(botR, COLOR_PAIR(4));
        werase(botR);
        box(botR, 0, 0);
        mvwprintw(botR, 1, 2, "NETWORK");

        /* Print each line of ip output */
        if (net) {
            char *saveptr = NULL;
            char *line = strtok_r(net, "\n", &saveptr);
            int y = 2;
            while (line && y < (max_y - half_y - 2)) {
                mvwprintw(botR, y, 2, "%s", line);
                line = strtok_r(NULL, "\n", &saveptr);
                y++;
            }
            free(net);
        } else {
            mvwprintw(botR, 2, 2, "No data");
        }
        wrefresh(botR);

        refresh();
        sleep(REFRESH_SEC);
    }

    /* Cleanup */
    delwin(topL);
    delwin(topR);
    delwin(botL);
    delwin(botR);
    endwin();
    return 0;
}
