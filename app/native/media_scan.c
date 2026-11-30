#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <strings.h>
#include <unistd.h>

struct paths {
    char *data;
    size_t length;
    size_t capacity;
};

static int append_path(struct paths *paths, const char *name, size_t bytes) {
    if (bytes > (size_t)-1 - paths->length) {
        return -1;
    }
    const size_t required = paths->length + bytes;
    if (required > paths->capacity) {
        size_t capacity = paths->capacity <= (size_t)-1 / 2 ? paths->capacity * 2 : required;
        if (capacity < required) {
            capacity = required;
        }
        char *data = realloc(paths->data, capacity);
        if (data == NULL) {
            return -1;
        }
        paths->data = data;
        paths->capacity = capacity;
    }
    memcpy(paths->data + paths->length, name, bytes);
    paths->length = required;
    return 0;
}

static int is_video(const char *name) {
    name += strspn(name, ".");
    const char *extension = strrchr(name, '.');
    return extension != NULL &&
           (strcasecmp(extension, ".mp4") == 0 || strcasecmp(extension, ".m4v") == 0 ||
            strcasecmp(extension, ".mov") == 0 || strcasecmp(extension, ".webm") == 0);
}

static int scan(int fd, char *path, size_t prefix, struct paths *paths, unsigned int depth) {
    if (fd < 0) {
        return -1;
    }
    DIR *directory = depth <= 128 ? fdopendir(fd) : NULL;
    if (directory == NULL) {
        close(fd);
        return -1;
    }
    int result = 0;
    for (;;) {
        errno = 0;
        const struct dirent *entry = readdir(directory);
        if (entry == NULL) {
            result = errno == 0 ? 0 : -1;
            break;
        }
        const char *name = entry->d_name;
        if (strcmp(name, ".") == 0 || strcmp(name, "..") == 0) {
            continue;
        }
        if (entry->d_type != DT_DIR && entry->d_type != DT_UNKNOWN &&
            (entry->d_type != DT_REG || !is_video(name))) {
            continue;
        }
        const size_t bytes = strlen(name) + 1;
        if (bytes >= PATH_MAX - prefix) {
            result = -1;
            break;
        }
        path[prefix] = '/';
        memcpy(path + prefix + 1, name, bytes);
        unsigned char type = entry->d_type;
        if (type == DT_UNKNOWN) {
            struct stat info;
            if (fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) != 0) {
                result = -1;
                break;
            }
            type = S_ISDIR(info.st_mode) ? DT_DIR : S_ISREG(info.st_mode) ? DT_REG : DT_UNKNOWN;
        }
        if (type == DT_DIR) {
            const int child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
            result = scan(child, path, prefix + bytes, paths, depth + 1);
        } else if (type == DT_REG && is_video(name)) {
            result = append_path(paths, path, prefix + bytes + 1);
        }
        if (result != 0) {
            break;
        }
    }
    path[prefix] = '\0';
    closedir(directory);
    return result;
}

// Return NUL-separated filesystem paths. The caller frees the output even if empty.
__attribute__((visibility("default")))
int fauteuil_scan_media(const char *root, char **output, size_t *length) {
    char path[PATH_MAX];
    const size_t bytes = strlen(root);
    if (bytes >= sizeof(path)) {
        return -1;
    }
    memcpy(path, root, bytes + 1);
    struct paths matches = {0};
    const int fd = open(root, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (scan(fd, path, bytes, &matches, 0) != 0) {
        free(matches.data);
        return -1;
    }
    *output = matches.data;
    *length = matches.length;
    return 0;
}

__attribute__((visibility("default")))
void fauteuil_free_media(void *paths) {
    free(paths);
}
