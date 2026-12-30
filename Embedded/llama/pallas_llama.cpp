// llama.cpp's server, run inside the app for the on-device model (本机模型). The app starts it on a
// thread of its own, on loopback, and the engine talks to it like any OpenAI-compatible server.
//
// llama-server's own main installs SIGINT/SIGTERM handlers; the engine shares this process, so start it
// the way llama-cli embeds it (no signal handlers) and stop it through pallas_llama_stop.
#include "arg.h"
#include "common.h"
#include "llama.h"
#include "log.h"

#include <clocale>
#include <csignal>

int llama_server(common_params & params, int argc, char ** argv);
void llama_server_terminate();
void server_stream_session_manager_start();

// Blocks until the server stops. Returns 0 after a normal stop, non-zero when it could not start.
extern "C" __attribute__((visibility("default"))) int pallas_llama_serve(int argc, char ** argv) {
    std::setlocale(LC_NUMERIC, "C");
    signal(SIGPIPE, SIG_IGN);
    common_params params;
    common_init();
    server_stream_session_manager_start();
    if (!common_params_parse(argc, argv, params, LLAMA_EXAMPLE_SERVER)) {
        return 2;
    }
    llama_backend_init();
    llama_numa_init(params.numa);
    const int result = llama_server(params, argc, argv);
    common_log_flush(common_log_main());
    return result;
}

// Only call while pallas_llama_serve is running and /health has answered: before that the stop handler
// is not set yet, and after it returns the handler points at the finished run.
extern "C" __attribute__((visibility("default"))) void pallas_llama_stop(void) {
    llama_server_terminate();
}
