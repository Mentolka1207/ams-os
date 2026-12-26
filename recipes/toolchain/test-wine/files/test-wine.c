// Программа Windows для ci/vm.sh: test-wine.exe hello | d3d11 | d3d12. Ответ пишет в файл из второго параметра.
#define COBJMACROS
#define INITGUID
#include <d3d11.h>
#include <d3d12.h>
#include <stdio.h>
#include <string.h>
#include <windows.h>

static FILE *out;

static LRESULT CALLBACK on_message(HWND window, UINT message, WPARAM w, LPARAM l) {
    if (message == WM_DESTROY)
        PostQuitMessage(0);
    return DefWindowProcW(window, message, w, l);
}

static int fail(const char *what, HRESULT result) {
    fprintf(out, "%s: %08lx\n", what, (unsigned long)result);
    return 1;
}

static int use_d3d11(void) {
    WNDCLASSW class = {.lpfnWndProc = on_message, .hInstance = GetModuleHandleW(NULL), .lpszClassName = L"ams-test-wine"};
    RegisterClassW(&class);
    HWND window = CreateWindowW(class.lpszClassName, L"AMS Direct3D 11", WS_OVERLAPPEDWINDOW | WS_VISIBLE, 0, 0, 480, 360, NULL, NULL, class.hInstance, NULL);
    DXGI_SWAP_CHAIN_DESC wanted = {
        .BufferDesc = {.Format = DXGI_FORMAT_B8G8R8A8_UNORM},
        .SampleDesc = {.Count = 1},
        .BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT,
        .BufferCount = 2,
        .OutputWindow = window,
        .Windowed = TRUE,
        .SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD,
    };
    IDXGISwapChain *chain;
    ID3D11Device *device;
    ID3D11DeviceContext *context;
    D3D_FEATURE_LEVEL level;
    HRESULT result = D3D11CreateDeviceAndSwapChain(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0, D3D11_SDK_VERSION, &wanted, &chain, &device, &level, &context);
    if (FAILED(result))
        return fail("D3D11CreateDeviceAndSwapChain", result);
    IDXGIDevice *dxgi;
    IDXGIAdapter *adapter;
    DXGI_ADAPTER_DESC about;
    ID3D11Device_QueryInterface(device, &IID_IDXGIDevice, (void **)&dxgi);
    IDXGIDevice_GetAdapter(dxgi, &adapter);
    IDXGIAdapter_GetDesc(adapter, &about);
    fprintf(out, "d3d11 %x %ls\n", level, about.Description);
    fflush(out);

    // Этот цвет ищет на экране ci/vm.sh: 33cc66.
    const float colour[] = {0.2f, 0.8f, 0.4f, 1.0f};
    for (;;) {
        MSG message;
        while (PeekMessageW(&message, NULL, 0, 0, PM_REMOVE)) {
            if (message.message == WM_QUIT)
                return 0;
            TranslateMessage(&message);
            DispatchMessageW(&message);
        }
        ID3D11Texture2D *buffer;
        ID3D11RenderTargetView *view;
        IDXGISwapChain_GetBuffer(chain, 0, &IID_ID3D11Texture2D, (void **)&buffer);
        ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)buffer, NULL, &view);
        ID3D11DeviceContext_ClearRenderTargetView(context, view, colour);
        ID3D11RenderTargetView_Release(view);
        ID3D11Texture2D_Release(buffer);
        result = IDXGISwapChain_Present(chain, 1, 0);
        if (FAILED(result))
            return fail("Present", result);
    }
}

static int use_d3d12(void) {
    ID3D12Device *device;
    HRESULT result = D3D12CreateDevice(NULL, D3D_FEATURE_LEVEL_11_0, &IID_ID3D12Device, (void **)&device);
    if (FAILED(result))
        return fail("D3D12CreateDevice", result);
    fprintf(out, "d3d12\n");
    return 0;
}

int main(int count, char **words) {
    out = count > 2 ? fopen(words[2], "w") : stdout;
    if (!out || count < 2)
        return 2;
    int code = !strcmp(words[1], "d3d11") ? use_d3d11() : !strcmp(words[1], "d3d12") ? use_d3d12() : 0;
    if (!strcmp(words[1], "hello"))
        fprintf(out, "hello %d\n", (int)sizeof(void *) * 8);
    fclose(out);
    return code;
}
