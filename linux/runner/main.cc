#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "my_application.h"

// Flutters Grafik-Engine (Impeller) braucht OpenGL ES 3. Ältere Grafikchips (z.B. Intel HD
// Ironlake, MacBook Pro 2010) können nur ES 2.0 – dann bliebe das Fenster leer. Vor dem Start
// wird deshalb per EGL geprüft, ob eine ES-3-Konfiguration existiert; falls nicht, wird Mesas
// Software-Renderer (llvmpipe) verwendet. Überschreiben: FINANZEN_SOFTWARE_GL=1 bzw. =0.
namespace {

typedef void* EGLDisplay;
typedef void* EGLConfig;
typedef int EGLint;
typedef unsigned int EGLBoolean;
typedef unsigned int EGLenum;

bool HasGles3() {
  void* lib = dlopen("libEGL.so.1", RTLD_LAZY | RTLD_LOCAL);
  if (lib == nullptr) return false;
  auto getDisplay = reinterpret_cast<EGLDisplay (*)(void*)>(dlsym(lib, "eglGetDisplay"));
  auto initialize = reinterpret_cast<EGLBoolean (*)(EGLDisplay, EGLint*, EGLint*)>(dlsym(lib, "eglInitialize"));
  auto bindApi = reinterpret_cast<EGLBoolean (*)(EGLenum)>(dlsym(lib, "eglBindAPI"));
  auto chooseConfig = reinterpret_cast<EGLBoolean (*)(EGLDisplay, const EGLint*, EGLConfig*, EGLint, EGLint*)>(
      dlsym(lib, "eglChooseConfig"));
  auto terminate = reinterpret_cast<EGLBoolean (*)(EGLDisplay)>(dlsym(lib, "eglTerminate"));
  bool ok = false;
  if (getDisplay && initialize && bindApi && chooseConfig && terminate) {
    EGLDisplay dpy = getDisplay(nullptr);  // EGL_DEFAULT_DISPLAY
    EGLint major = 0, minor = 0;
    if (dpy != nullptr && initialize(dpy, &major, &minor)) {
      const EGLenum kOpenGlEsApi = 0x30A0;  // EGL_OPENGL_ES_API
      const EGLint attribs[] = {
          0x3040 /* EGL_RENDERABLE_TYPE */, 0x0040 /* EGL_OPENGL_ES3_BIT */,
          0x3038 /* EGL_NONE */};
      EGLConfig config = nullptr;
      EGLint count = 0;
      ok = bindApi(kOpenGlEsApi) && chooseConfig(dpy, attribs, &config, 1, &count) && count > 0;
      terminate(dpy);
    }
  }
  dlclose(lib);
  return ok;
}

void ChooseRenderer() {
  const char* force = getenv("FINANZEN_SOFTWARE_GL");
  if (force != nullptr && strcmp(force, "0") == 0) return;
  if ((force != nullptr && strcmp(force, "1") == 0) || !HasGles3()) {
    setenv("LIBGL_ALWAYS_SOFTWARE", "1", 1);
    fprintf(stderr, "Finanzen: Grafikkarte ohne OpenGL ES 3 – verwende Software-Rendering.\n");
  }
}

}  // namespace

int main(int argc, char** argv) {
  ChooseRenderer();
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
