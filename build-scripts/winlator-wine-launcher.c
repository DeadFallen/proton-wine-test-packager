#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

extern char **environ;

int main(int argc, char **argv)
{
    char executable[PATH_MAX];
    char **child_argv;
    ssize_t length;
    char *slash, *name;
    int i;

    const char *use_egl = getenv("WINE_USE_EGL");
    if (!use_egl || !*use_egl)
        setenv("WINE_USE_EGL", "1", 1);

    length = readlink("/proc/self/exe", executable, sizeof(executable) - 1);
    if (length < 0 || (size_t)length >= sizeof(executable) - 1)
    {
        perror("readlink /proc/self/exe");
        return 126;
    }
    executable[length] = '\0';

    slash = strrchr(executable, '/');
    if (!slash || (size_t)(slash + 1 - executable) + sizeof("wine.real") > sizeof(executable))
    {
        fprintf(stderr, "cannot locate sibling wine.real\n");
        return 126;
    }
    strcpy(slash + 1, "wine.real");

    child_argv = calloc((size_t)argc + 1, sizeof(*child_argv));
    if (!child_argv)
    {
        perror("calloc");
        return 126;
    }

    name = argv[0] ? strrchr(argv[0], '/') : NULL;
    child_argv[0] = name ? name + 1 : (argv[0] ? argv[0] : "wine");
    for (i = 1; i < argc; ++i) child_argv[i] = argv[i];

    execve(executable, child_argv, environ);
    perror("execve wine.real");
    return errno == ENOENT ? 127 : 126;
}