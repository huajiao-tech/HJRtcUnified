#include "OGEGLCore.h"
#include "JFLogs.h"

NS_OPENGL_BEGIN

#if defined(HarmonyOS)
#define CASE_EGL_STR(value) \
    case value:             \
        return #value
const char *GetEglErrorString()
{
    EGLint error = eglGetError();
    switch (error) {
        CASE_EGL_STR(EGL_SUCCESS);
        CASE_EGL_STR(EGL_NOT_INITIALIZED);
        CASE_EGL_STR(EGL_BAD_ACCESS);
        CASE_EGL_STR(EGL_BAD_ALLOC);
        CASE_EGL_STR(EGL_BAD_ATTRIBUTE);
        CASE_EGL_STR(EGL_BAD_CONTEXT);
        CASE_EGL_STR(EGL_BAD_CONFIG);
        CASE_EGL_STR(EGL_BAD_CURRENT_SURFACE);
        CASE_EGL_STR(EGL_BAD_DISPLAY);
        CASE_EGL_STR(EGL_BAD_SURFACE);
        CASE_EGL_STR(EGL_BAD_MATCH);
        CASE_EGL_STR(EGL_BAD_PARAMETER);
        CASE_EGL_STR(EGL_BAD_NATIVE_PIXMAP);
        CASE_EGL_STR(EGL_BAD_NATIVE_WINDOW);
        CASE_EGL_STR(EGL_CONTEXT_LOST);
        default:
            return "Unknow Error";
    }
}
#undef CASE_EGL_STR
#endif

OGEGLCore::OGEGLCore()
{

}
OGEGLCore::~OGEGLCore()
{

}

int OGEGLCore::init()
{
    int i_err = 0;
    do
    {
#if defined(HarmonyOS)
        m_eglDisplay = eglGetDisplay(EGL_DEFAULT_DISPLAY);
        if (m_eglDisplay == EGL_NO_DISPLAY)
        {
            JFLoge("{} eglGetDisplay: unable to get EGL display:{}", m_insName, GetEglErrorString());
            i_err = -1;
            break;
        }

        EGLint majorVersion;
        EGLint minorVersion;
        if (!eglInitialize(m_eglDisplay, &majorVersion, &minorVersion))
        {
            JFLoge("{} eglInitialize: unable to initialize EGL display:{}", m_insName, GetEglErrorString());
            i_err = -1;
            break;
        }

        const EGLint ATTRIB_LIST[] = {
            // Key,value.
            EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
            EGL_RED_SIZE, 8,
            EGL_GREEN_SIZE, 8,
            EGL_BLUE_SIZE, 8,
            EGL_ALPHA_SIZE, 8,
            EGL_RENDERABLE_TYPE,
            EGL_OPENGL_ES2_BIT,
            // End.
            EGL_NONE};

        // Select configuration.
        const EGLint maxConfigSize = 1;
        EGLint numConfigs;
        if (!eglChooseConfig(m_eglDisplay, ATTRIB_LIST, &m_eglConfig, maxConfigSize, &numConfigs))
        {
            JFLoge("{} eglChooseConfig: unable to choose configs:{}", m_insName, GetEglErrorString());
            i_err = -1;
            break;
        }
        const EGLint CONTEXT_ATTRIBS[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};
        m_eglContext = eglCreateContext(m_eglDisplay, m_eglConfig, EGL_NO_CONTEXT, CONTEXT_ATTRIBS);
        if (m_eglContext == EGL_NO_CONTEXT)
        {
            JFLoge("{} eglCreateContext error:{}", m_insName, GetEglErrorString());
            i_err = -1;
            break;
        }
#endif
    } while (false);
    return i_err;
}
//EGLSurface OGEGLCore::getEglSurface(bool i_bOffScreen)
//{
//    return i_bOffScreen ? m_eglOffScreenSurface : m_eglSurface;
//}
int OGEGLCore::makeCurrent(EGLSurface i_surface)
{
    int i_err = 0;
    do
    {
 #if defined(HarmonyOS)
        if (m_eglDisplay == EGL_NO_DISPLAY)
        {
            i_err = -1;
            JFLoge("{} makeCurrent: no display", m_insName);
            break;
        }
        if (m_eglContext == EGL_NO_CONTEXT)
        {
            i_err = -1;
            JFLoge("{} makeCurrent: no context", m_insName);
            break;
        }
        if (!eglMakeCurrent(m_eglDisplay, i_surface, i_surface, m_eglContext))
        {
            i_err = -1;
            JFLoge("{} makeCurrent: error {}", m_insName, GetEglErrorString());
            break;
        }
#endif
    } while (false);
    return i_err;
}
int OGEGLCore::swap(EGLSurface i_surface)
{
    int i_err = 0;
    do
    {
#if defined(HarmonyOS)
        if (m_eglDisplay == EGL_NO_DISPLAY)
        {
            i_err = -1;
            JFLoge("{} eglSwapBuffers: no display", m_insName);
            break;
        }
        if (!eglSwapBuffers(m_eglDisplay, i_surface))
        {
            i_err = -1;
            JFLoge("eglSwapBuffers: error {}", GetEglErrorString());
            break;
        }
#endif
    } while (false);
    return i_err;
}


int OGEGLCore::EGLSurfaceRelease(EGLSurface i_surface)
{
    int i_err = 0;
    do
    {
#if defined(HarmonyOS)
        if (m_eglDisplay == EGL_NO_DISPLAY)
        {
            i_err = -1;
            JFLoge("{} eglSwapBuffers: no display", m_insName);
            break;
        }
        if (i_surface != EGL_NO_SURFACE)
        {
            if (!eglDestroySurface(m_eglDisplay, i_surface))
            {
                JFLoge("{} eglDestroySurface: unable to destroy surface {}", m_insName, GetEglErrorString());
                break;
            }
            //lfs must call this; else next create eglCreateWindowSurface return 0 error; if make current, must make noting current;
            eglMakeCurrent(m_eglDisplay, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);

            i_surface = EGL_NO_SURFACE;
        }
#endif
    } while (false);
    JFLogi("EGLSurfaceRelease:{}", i_err);
    return i_err;
}
EGLSurface OGEGLCore::EGLSurfaceCreate(void *window)
{
    EGLSurface eglSurface = nullptr;
    do
    {
#if defined(HarmonyOS)
        m_eglWindow = reinterpret_cast<EGLNativeWindowType>(window);
        if (!m_eglWindow)
        {
            JFLoge("{} eglWindow_ is null", m_insName);
            break;
        }
        if (m_eglDisplay == EGL_NO_DISPLAY)
        {
            JFLoge("{} eglSwapBuffers: no display", m_insName);
            break;
        }
        eglMakeCurrent(m_eglDisplay, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        eglSurface = eglCreateWindowSurface(m_eglDisplay, m_eglConfig, m_eglWindow, NULL);
        if (eglSurface == EGL_NO_SURFACE)
        {
            JFLoge("{} eglCreateWindowSurface: error {}", m_insName, GetEglErrorString());
            eglSurface = nullptr;
            break;
        }
#endif
    } while (false);
    return eglSurface;
}

EGLSurface OGEGLCore::EGLGetOffScreenSurface() const
{
    return m_eglOffScreenSurface;
}
//EGLSurface OGEGLCore::EGLGetSurface() const
//{
//    return m_eglSurface;
//}
int OGEGLCore::EGLOffScreenSurfaceCreate(int width, int height)
{
    int i_err = 0;
    do
    {
#if defined(HarmonyOS)
         if (m_eglDisplay != EGL_NO_DISPLAY)
         {
            const EGLint surfaceAttribs[] = {
                EGL_WIDTH, width,
                EGL_HEIGHT, height,
                EGL_NONE};

            m_eglOffScreenSurface = eglCreatePbufferSurface(m_eglDisplay, m_eglConfig, surfaceAttribs);
            if (m_eglOffScreenSurface == EGL_NO_SURFACE)
            {
                i_err = -1;
                JFLoge("{} eglCreatePbufferSurface: error {}", m_insName, GetEglErrorString());
                break;
            }
        }
#endif
    } while (false);
    return i_err;
}

void OGEGLCore::done()
{
    priDone();
}

// void OGEGLCore::makeNoCurrent() const {
// #if defined(HarmonyOS)
//     eglMakeCurrent(m_eglDisplay, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
// #endif
// }

EGLContext OGEGLCore::getEglContext() const {
    return m_eglContext;
}

void OGEGLCore::priDone()
{
#if defined(HarmonyOS)
    if (m_eglDisplay != EGL_NO_DISPLAY)
    {
        if (m_eglOffScreenSurface != EGL_NO_SURFACE)
        {
            eglDestroySurface(m_eglDisplay, m_eglOffScreenSurface);
            m_eglOffScreenSurface = EGL_NO_SURFACE;
            JFLogi("{} eglDestroySurface m_eglOffScreenSurface", m_insName);
        }
        if (m_eglContext != EGL_NO_CONTEXT)
        {
            eglDestroyContext(m_eglDisplay, m_eglContext);
            m_eglContext = EGL_NO_CONTEXT;
            JFLogi("{} eglDestroyContext m_eglContext", m_insName);
        }
        JFLogi("eglMakeCurrent no surface and no context");
        eglMakeCurrent(m_eglDisplay, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        eglTerminate(m_eglDisplay);
        JFLogi("{} eglTerminate", m_insName);
        m_eglDisplay = EGL_NO_DISPLAY;
    }
#endif
}

NS_OPENGL_END