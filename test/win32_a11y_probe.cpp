// A UI Automation client for `native_win32_a11y.zig`. It reads the window as
// Narrator or Accessibility Insights does: through `IUIAutomation`. It runs
// on a worker thread, never on the UI thread of the window.
#include <windows.h>
#include <uiautomation.h>
#include <cstdio>
#include <cstring>
#include <string>

namespace {
IUIAutomation *automation = nullptr;
IUIAutomationElement *root = nullptr;

IUIAutomationElement *find(const wchar_t *name, long control_type) {
    if (!root) return nullptr;
    VARIANT v;
    IUIAutomationCondition *by_name = nullptr, *by_type = nullptr, *both = nullptr;
    v.vt = VT_BSTR;
    v.bstrVal = SysAllocString(name);
    HRESULT hr = automation->CreatePropertyCondition(UIA_NamePropertyId, v, &by_name);
    VariantClear(&v);
    if (FAILED(hr)) return nullptr;
    v.vt = VT_I4;
    v.lVal = control_type;
    hr = automation->CreatePropertyCondition(UIA_ControlTypePropertyId, v, &by_type);
    if (SUCCEEDED(hr)) hr = automation->CreateAndCondition(by_name, by_type, &both);
    IUIAutomationElement *found = nullptr;
    if (SUCCEEDED(hr)) root->FindFirst(TreeScope_Descendants, both, &found);
    if (both) both->Release();
    if (by_type) by_type->Release();
    if (by_name) by_name->Release();
    return found;
}

template <class P>
P *pattern(IUIAutomationElement *element, PATTERNID id, REFIID iid) {
    IUnknown *unknown = nullptr;
    if (FAILED(element->GetCurrentPattern(id, &unknown)) || !unknown) return nullptr;
    P *result = nullptr;
    unknown->QueryInterface(iid, (void **)&result);
    unknown->Release();
    return result;
}
}

extern "C" {

// Connects to the window. Returns 0 on success.
int fabrum_probe_init(HWND hwnd) {
    CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    if (FAILED(CoCreateInstance(CLSID_CUIAutomation, nullptr, CLSCTX_INPROC_SERVER, IID_IUIAutomation, (void **)&automation))) return 1;
    if (FAILED(automation->ElementFromHandle(hwnd, &root))) return 2;
    return 0;
}

void fabrum_probe_shutdown(void) {
    if (root) root->Release();
    if (automation) automation->Release();
    root = nullptr;
    automation = nullptr;
    CoUninitialize();
}

// Finds an element by name and control type. Writes a line `enabled,
// focusable, left, top, width, height, help text` to `out`. Returns 1 if
// found.
int fabrum_probe_describe(const wchar_t *name, long control_type, char *out, size_t cap) {
    IUIAutomationElement *e = find(name, control_type);
    if (!e) return 0;
    BOOL enabled = FALSE, focusable = FALSE;
    RECT r = {};
    BSTR help = nullptr;
    e->get_CurrentIsEnabled(&enabled);
    e->get_CurrentIsKeyboardFocusable(&focusable);
    e->get_CurrentBoundingRectangle(&r);
    e->get_CurrentHelpText(&help);
    char help_utf8[128] = {};
    if (help) WideCharToMultiByte(CP_UTF8, 0, help, -1, help_utf8, sizeof help_utf8 - 1, nullptr, nullptr);
    snprintf(out, cap, "%d,%d,%ld,%ld,%ld,%ld,%s", (int)enabled, (int)focusable, r.left, r.top, r.right - r.left, r.bottom - r.top, help_utf8);
    SysFreeString(help);
    e->Release();
    return 1;
}

// Counts the descendants of an element with `child_type`.
int fabrum_probe_count(const wchar_t *name, long control_type, long child_type) {
    IUIAutomationElement *e = find(name, control_type);
    if (!e) return -1;
    VARIANT v;
    v.vt = VT_I4;
    v.lVal = child_type;
    IUIAutomationCondition *condition = nullptr;
    int n = -1;
    if (SUCCEEDED(automation->CreatePropertyCondition(UIA_ControlTypePropertyId, v, &condition))) {
        IUIAutomationElementArray *all = nullptr;
        if (SUCCEEDED(e->FindAll(TreeScope_Descendants, condition, &all)) && all) {
            int length = 0;
            all->get_Length(&length);
            n = length;
            all->Release();
        }
        condition->Release();
    }
    e->Release();
    return n;
}

int fabrum_probe_invoke(const wchar_t *name, long control_type) {
    IUIAutomationElement *e = find(name, control_type);
    if (!e) return 1;
    auto *p = pattern<IUIAutomationInvokePattern>(e, UIA_InvokePatternId, IID_IUIAutomationInvokePattern);
    int result = 2;
    if (p) {
        result = SUCCEEDED(p->Invoke()) ? 0 : 3;
        p->Release();
    }
    e->Release();
    return result;
}

// Toggles an element and returns its toggle state after, or -1.
int fabrum_probe_toggle(const wchar_t *name, long control_type, int toggle) {
    IUIAutomationElement *e = find(name, control_type);
    if (!e) return -1;
    auto *p = pattern<IUIAutomationTogglePattern>(e, UIA_TogglePatternId, IID_IUIAutomationTogglePattern);
    int state = -1;
    if (p) {
        if (toggle && FAILED(p->Toggle())) state = -2;
        else {
            ToggleState s = ToggleState_Off;
            if (SUCCEEDED(p->get_CurrentToggleState(&s))) state = (int)s;
        }
        p->Release();
    }
    e->Release();
    return state;
}

// Reads (set 0) or sets (set 1) the number of a range element. Returns 0 on
// success.
int fabrum_probe_range(const wchar_t *name, long control_type, int set, double *value) {
    IUIAutomationElement *e = find(name, control_type);
    if (!e) return 1;
    auto *p = pattern<IUIAutomationRangeValuePattern>(e, UIA_RangeValuePatternId, IID_IUIAutomationRangeValuePattern);
    int result = 2;
    if (p) {
        HRESULT hr = set ? p->SetValue(*value) : p->get_CurrentValue(value);
        result = SUCCEEDED(hr) ? 0 : 3;
        p->Release();
    }
    e->Release();
    return result;
}

// The element with keyboard focus, as `name|control type`.
int fabrum_probe_focused(char *out, size_t cap) {
    IUIAutomationElement *e = nullptr;
    if (FAILED(automation->GetFocusedElement(&e)) || !e) return 0;
    BSTR name = nullptr;
    CONTROLTYPEID type = 0;
    e->get_CurrentName(&name);
    e->get_CurrentControlType(&type);
    char utf8[128] = {};
    if (name) WideCharToMultiByte(CP_UTF8, 0, name, -1, utf8, sizeof utf8 - 1, nullptr, nullptr);
    snprintf(out, cap, "%s|%d", utf8, (int)type);
    SysFreeString(name);
    e->Release();
    return 1;
}

int fabrum_probe_set_focus(const wchar_t *name, long control_type) {
    IUIAutomationElement *e = find(name, control_type);
    if (!e) return 1;
    int result = SUCCEEDED(e->SetFocus()) ? 0 : 2;
    e->Release();
    return result;
}

// The element at a screen point, as `name|control type`.
int fabrum_probe_from_point(long x, long y, char *out, size_t cap) {
    POINT p = { x, y };
    IUIAutomationElement *e = nullptr;
    if (FAILED(automation->ElementFromPoint(p, &e)) || !e) return 0;
    BSTR name = nullptr;
    CONTROLTYPEID type = 0;
    e->get_CurrentName(&name);
    e->get_CurrentControlType(&type);
    char utf8[128] = {};
    if (name) WideCharToMultiByte(CP_UTF8, 0, name, -1, utf8, sizeof utf8 - 1, nullptr, nullptr);
    snprintf(out, cap, "%s|%d", utf8, (int)type);
    SysFreeString(name);
    e->Release();
    return 1;
}

// Whether a native control of the window is found beside the drawn nodes:
// the first element with `control_type`.
int fabrum_probe_has_type(long control_type) {
    VARIANT v;
    v.vt = VT_I4;
    v.lVal = control_type;
    IUIAutomationCondition *condition = nullptr;
    int found = 0;
    if (SUCCEEDED(automation->CreatePropertyCondition(UIA_ControlTypePropertyId, v, &condition))) {
        IUIAutomationElement *e = nullptr;
        if (SUCCEEDED(root->FindFirst(TreeScope_Descendants, condition, &e)) && e) {
            found = 1;
            e->Release();
        }
        condition->Release();
    }
    return found;
}

}
