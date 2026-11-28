/* setsid-mini — K4 的 BusyBox 1.7.2 没有 setsid applet，而 KUAL 的 Kindlet stop
 * 会等满整个进程组的存活（真机实证：KindletBooklet:stop:timeTaken=121476ms 恰等于
 * app 运行时长，stop 完成即抛 "Failed to transition to shutdown state" 弹
 * 「发生错误」）。shell 的 `cmd &` 无法脱离进程组——只有新会话能逃。
 *
 * 用法：setsid cmd [args...] —— fork 出子进程转新会话后 execvp，父进程立即返回，
 * 调用方（start.sh wrapper）不等；body 由 init 收养，从此与 Kindlet 进程组无关。
 */
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv)
{
    if (argc < 2) {
        fprintf(stderr, "usage: setsid cmd [args...]\n");
        return 2;
    }
    if (fork() > 0)
        return 0;                       /* 父即退：调用方不等，不产生僵尸（无 wait） */
    if (setsid() < 0)
        perror("setsid");               /* 已是组长时会失败——fork 后不会，继续无妨 */
    execvp(argv[1], argv + 1);
    perror("execvp");
    return 127;
}
