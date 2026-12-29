#import <Foundation/Foundation.h>
#import <Security/Authorization.h>
#import <Security/AuthorizationTags.h>
#include <fcntl.h>
#include <string>
#include <sys/socket.h>
#include <unistd.h>

// authopen -stdoutpipe returns one descriptor via SCM_RIGHTS. Never use -w:
// it would truncate the file before Rust can verify its identity.
static int receiveFile(int socket) {
    char data[16];
    iovec buffer = {data, sizeof(data)};
    alignas(cmsghdr) char control[CMSG_SPACE(sizeof(int))];
    msghdr message = {};
    message.msg_iov = &buffer;
    message.msg_iovlen = 1;
    message.msg_control = control;
    message.msg_controllen = sizeof(control);
    ssize_t size;
    do {
        size = recvmsg(socket, &message, 0);
    } while (size < 0 && errno == EINTR);
    if (size <= 0) return -1;
    auto *header = CMSG_FIRSTHDR(&message);
    if (!header || header->cmsg_level != SOL_SOCKET || header->cmsg_type != SCM_RIGHTS ||
        header->cmsg_len != CMSG_LEN(sizeof(int))) return -1;
    int fd;
    memcpy(&fd, CMSG_DATA(header), sizeof(fd));
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) == -1) {
        close(fd);
        return -1;
    }
    return fd;
}

static int openFile(const char *path, AuthorizationRef authorization) {
    AuthorizationExternalForm token;
    if (AuthorizationMakeExternalForm(authorization, &token) != errAuthorizationSuccess) return -1;
    int sockets[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, sockets) != 0) return -1;
    NSFileHandle *child = [[NSFileHandle alloc] initWithFileDescriptor:sockets[1] closeOnDealloc:YES];
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/libexec/authopen"];
    task.arguments = @[@"-extauth", @"-stdoutpipe", @"-o",
                       @(O_RDWR).stringValue, @(path)];
    task.standardInput = child;
    task.standardOutput = child;
    int fd = -1;
    if (write(sockets[0], &token, sizeof(token)) == sizeof(token) &&
        [task launchAndReturnError:nil]) {
        [child closeFile];
        [task waitUntilExit];
        if (task.terminationStatus == 0) fd = receiveFile(sockets[0]);
    }
    close(sockets[0]);
    return fd;
}

// The caller owns the returned descriptor. -2 is user cancellation, -1 is failure.
extern "C" int codit_authorized_open(const char *path) {
    std::string name = std::string("sys.openfile.readwrite.") + path;
    std::string prompt = std::string("Codit 需要管理员授权才能保存文件。\n") + path;
    AuthorizationItem right = {name.c_str(), 0, nullptr, 0};
    AuthorizationRights rights = {1, &right};
    AuthorizationItem message = {kAuthorizationEnvironmentPrompt, prompt.size(), prompt.data(), 0};
    AuthorizationEnvironment environment = {1, &message};
    AuthorizationRef authorization = nullptr;
    auto flags = kAuthorizationFlagInteractionAllowed | kAuthorizationFlagExtendRights |
                 kAuthorizationFlagPreAuthorize;
    OSStatus status = AuthorizationCreate(&rights, &environment, flags, &authorization);
    if (status == errAuthorizationCanceled) return -2;
    if (status != errAuthorizationSuccess) return -1;
    int fd = openFile(path, authorization);
    AuthorizationFree(authorization, kAuthorizationFlagDestroyRights);
    return fd;
}
