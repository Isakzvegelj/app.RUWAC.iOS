#define _DEFAULT_SOURCE
#include <fcntl.h>
#include <stdio.h>
#include <termios.h>
#include <unistd.h>

int main(int argc, char **argv)
{
    struct termios state;
    if (argc != 2 || tcgetattr(STDIN_FILENO, &state) != 0) return 1;
    cfmakeraw(&state);
    if (tcsetattr(STDIN_FILENO, TCSANOW, &state) != 0) return 1;

    int receipt = open(argv[1], O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0600);
    if (receipt < 0) return 1;

    fputs("\033[?2004hGPT-fixture\r\n› \r\n", stdout);
    fflush(stdout);
    const unsigned char marker[] = "\033[201~";
    size_t matched = 0;
    unsigned int image_number = 0;
    unsigned char byte;
    while (read(STDIN_FILENO, &byte, 1) == 1) {
        if (write(receipt, &byte, 1) != 1) return 1;
        matched = byte == marker[matched] ? matched + 1 : (size_t)(byte == marker[0]);
        if (matched == sizeof(marker) - 1) {
            printf("› [Image #%u]\r\n", ++image_number);
            fflush(stdout);
            matched = 0;
        }
    }
    return close(receipt) != 0;
}
