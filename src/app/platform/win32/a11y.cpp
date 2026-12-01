// UI Automation provider for the drawn content of one window.
//
// The COM ABI bridge only: the accessibility tree comes from Zig
// (`a11y.zig`), as a flat list of nodes after each frame. This file keeps a
// copy of the list, makes the COM objects that UI Automation asks for, and
// sends the actions of clients back to Zig.
//
// The base canvas of the window answers `WM_GETOBJECT` with a fragment
// root. Its fragments are the drawn nodes. The native child windows are not
// fragments of this file: UI Automation finds them through the window
// hierarchy, so they are siblings of the drawn fragments of the root.
//
// UI Automation calls a provider from other threads unless the provider
// asks for COM threading. All objects ask for it, so calls run on the
// thread that made them (the UI thread, which runs the frames). The mutex is
// a second guard. It is never held while this file calls into Zig or into
// UI Automation.
#include <windows.h>
#include <oleauto.h>
#include <uiautomation.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <memory>
#include <mutex>
#include <new>
#include <string>
#include <unordered_map>
#include <vector>

// The roles, flags and actions of a node, as in `a11y.zig`.
namespace {
enum Role {
    ROLE_NONE, ROLE_GROUP, ROLE_TEXT, ROLE_HEADING, ROLE_IMAGE, ROLE_BUTTON, ROLE_LINK, ROLE_CHECKBOX, ROLE_SWITCH,
    ROLE_RADIO, ROLE_SLIDER, ROLE_PROGRESS, ROLE_TEXT_INPUT, ROLE_SPIN_BUTTON, ROLE_POPUP_BUTTON, ROLE_LIST,
    ROLE_LIST_ITEM, ROLE_TAB, ROLE_DIALOG, ROLE_MENU, ROLE_MENU_ITEM, ROLE_NATIVE,
};
enum Flag : unsigned {
    F_CHECKED_PRESENT = 1u << 0, F_CHECKED = 1u << 1, F_SELECTED_PRESENT = 1u << 2, F_SELECTED = 1u << 3,
    F_EXPANDED_PRESENT = 1u << 4, F_EXPANDED = 1u << 5, F_DISABLED = 1u << 6, F_BUSY = 1u << 7,
    F_FOCUSABLE = 1u << 8, F_FOCUSED = 1u << 9, F_NATIVE = 1u << 10, F_INDEX_PRESENT = 1u << 11,
    F_COUNT_PRESENT = 1u << 12, F_LINK = 1u << 13, F_DOM_TEXT = 1u << 14,
};
enum Action { A_PRESS, A_FOCUS, A_INCREMENT, A_DECREMENT, A_SET_VALUE, A_SCROLL_INTO_VIEW };

#ifndef UIA_HeadingLevelPropertyId
#define UIA_HeadingLevelPropertyId 30173
#endif
#ifndef UIA_PositionInSetPropertyId
#define UIA_PositionInSetPropertyId 30152
#define UIA_SizeOfSetPropertyId 30153
#endif
}

extern "C" {
// One node of the tree, as in win32.zig. Strings are valid for the call.
struct fabrum_uia_node {
    uint64_t id, parent, owner, native;
    int role;
    unsigned flags, actions, level;
    double x, y, w, h;
    long index, count;
    const char *label;
    size_t label_len;
    int value_kind; // 0 none, 1 text, 2 number
    const char *text;
    size_t text_len;
    double now, min, max;
};

// What the provider asks of the window. Called on the UI thread.
struct fabrum_uia_host {
    void *ctx;
    // A client asked for the tree (`enabled` 1).
    void (*state)(void *ctx, int enabled);
    // A client did `action` to node `id`. Returns whether it was done.
    bool (*action)(void *ctx, uint64_t id, int action, double argument);
};
}

namespace {

struct NodeData {
    uint64_t id = 0, parent = 0;
    int role = ROLE_NONE;
    unsigned flags = 0, actions = 0, level = 0;
    double x = 0, y = 0, w = 0, h = 0;
    long index = -1, count = -1;
    std::wstring label, text;
    int value_kind = 0;
    double now = 0, min = 0, max = 0;
    // The node that holds this one in the UI Automation tree, or zero for
    // the root. A native placeholder holds nothing: what is inside goes to
    // the holder of the placeholder.
    uint64_t holder = 0;
    std::vector<uint64_t> children;

    bool has(Action a) const { return (actions & (1u << a)) != 0; }
};

struct Shared {
    std::mutex mutex;
    bool alive = true;
    bool enabled = false;
    HWND window = nullptr; // the top-level window: points are relative to its client area
    HWND canvas = nullptr; // the base canvas: it answers WM_GETOBJECT
    fabrum_uia_host host{};
    std::unordered_map<uint64_t, NodeData> nodes;
    std::vector<uint64_t> order; // document order
    std::vector<uint64_t> top;   // the children of the root
    uint64_t focused = 0;
    IRawElementProviderSimple *root = nullptr; // owned by the state until it is destroyed
};

std::wstring widen(const char *bytes, size_t length) {
    if (!length) return {};
    int n = MultiByteToWideChar(CP_UTF8, 0, bytes, (int)length, nullptr, 0);
    std::wstring out((size_t)std::max(n, 0), L'\0');
    if (n > 0) MultiByteToWideChar(CP_UTF8, 0, bytes, (int)length, out.data(), n);
    return out;
}

double scale_of(HWND window) {
    UINT dpi = GetDpiForWindow(window);
    return (dpi ? dpi : 96) / 96.0;
}

long control_type(int role) {
    switch (role) {
    case ROLE_GROUP: return UIA_GroupControlTypeId;
    case ROLE_TEXT: case ROLE_HEADING: return UIA_TextControlTypeId;
    case ROLE_IMAGE: return UIA_ImageControlTypeId;
    case ROLE_BUTTON: case ROLE_SWITCH: return UIA_ButtonControlTypeId;
    case ROLE_LINK: return UIA_HyperlinkControlTypeId;
    case ROLE_CHECKBOX: return UIA_CheckBoxControlTypeId;
    case ROLE_RADIO: return UIA_RadioButtonControlTypeId;
    case ROLE_SLIDER: return UIA_SliderControlTypeId;
    case ROLE_PROGRESS: return UIA_ProgressBarControlTypeId;
    case ROLE_TEXT_INPUT: return UIA_EditControlTypeId;
    case ROLE_SPIN_BUTTON: return UIA_SpinnerControlTypeId;
    case ROLE_POPUP_BUTTON: return UIA_ComboBoxControlTypeId;
    case ROLE_LIST: return UIA_ListControlTypeId;
    case ROLE_LIST_ITEM: return UIA_ListItemControlTypeId;
    case ROLE_TAB: return UIA_TabItemControlTypeId;
    case ROLE_DIALOG: return UIA_WindowControlTypeId;
    case ROLE_MENU: return UIA_MenuControlTypeId;
    case ROLE_MENU_ITEM: return UIA_MenuItemControlTypeId;
    default: return UIA_CustomControlTypeId;
    }
}

bool uses_toggle(const NodeData &n) { return n.role == ROLE_CHECKBOX || n.role == ROLE_SWITCH; }
bool uses_selection(const NodeData &n) { return n.role == ROLE_RADIO || n.role == ROLE_TAB || (n.flags & F_SELECTED_PRESENT); }
bool uses_invoke(const NodeData &n) { return n.has(A_PRESS) && !uses_toggle(n) && !uses_selection(n) && !(n.flags & F_EXPANDED_PRESENT); }

// The value of a property that changes, for the events.
VARIANT variant_int(long v) {
    VARIANT r;
    VariantInit(&r);
    r.vt = VT_I4;
    r.lVal = v;
    return r;
}
VARIANT variant_bool(bool v) {
    VARIANT r;
    VariantInit(&r);
    r.vt = VT_BOOL;
    r.boolVal = v ? VARIANT_TRUE : VARIANT_FALSE;
    return r;
}
VARIANT variant_string(const std::wstring &s) {
    VARIANT r;
    VariantInit(&r);
    r.vt = VT_BSTR;
    r.bstrVal = SysAllocStringLen(s.data(), (UINT)s.size());
    return r;
}
VARIANT variant_double(double v) {
    VARIANT r;
    VariantInit(&r);
    r.vt = VT_R8;
    r.dblVal = v;
    return r;
}

bool copy_node(const std::shared_ptr<Shared> &shared, uint64_t id, NodeData &out) {
    std::lock_guard<std::mutex> lock(shared->mutex);
    if (!shared->alive) return false;
    auto it = shared->nodes.find(id);
    if (it == shared->nodes.end()) return false;
    out = it->second;
    return true;
}

bool perform(const std::shared_ptr<Shared> &shared, uint64_t id, Action action, double argument) {
    fabrum_uia_host host;
    {
        std::lock_guard<std::mutex> lock(shared->mutex);
        if (!shared->alive) return false;
        host = shared->host;
    }
    return host.action(host.ctx, id, (int)action, argument);
}

class Fragment;
IRawElementProviderSimple *make_fragment(const std::shared_ptr<Shared> &shared, uint64_t id);

// The root: the base canvas window.
class Root final : public IRawElementProviderSimple, public IRawElementProviderFragment, public IRawElementProviderFragmentRoot {
public:
    explicit Root(std::shared_ptr<Shared> shared) : shared_(std::move(shared)) {}

    // IUnknown
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (iid == IID_IUnknown || iid == IID_IRawElementProviderSimple) *out = static_cast<IRawElementProviderSimple *>(this);
        else if (iid == IID_IRawElementProviderFragment) *out = static_cast<IRawElementProviderFragment *>(this);
        else if (iid == IID_IRawElementProviderFragmentRoot) *out = static_cast<IRawElementProviderFragmentRoot *>(this);
        else return E_NOINTERFACE;
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return (ULONG)InterlockedIncrement(&refs_); }
    ULONG STDMETHODCALLTYPE Release() override {
        LONG n = InterlockedDecrement(&refs_);
        if (n == 0) delete this;
        return (ULONG)n;
    }

    // IRawElementProviderSimple
    HRESULT STDMETHODCALLTYPE get_ProviderOptions(ProviderOptions *out) override {
        *out = (ProviderOptions)(ProviderOptions_ServerSideProvider | ProviderOptions_UseComThreading);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetPatternProvider(PATTERNID, IUnknown **out) override {
        *out = nullptr;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetPropertyValue(PROPERTYID, VARIANT *out) override {
        // the window gives the rest: the name, the class, the control type
        VariantInit(out);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_HostRawElementProvider(IRawElementProviderSimple **out) override {
        HWND canvas;
        {
            std::lock_guard<std::mutex> lock(shared_->mutex);
            canvas = shared_->canvas;
        }
        if (!canvas) {
            *out = nullptr;
            return UIA_E_ELEMENTNOTAVAILABLE;
        }
        return UiaHostProviderFromHwnd(canvas, out);
    }

    // IRawElementProviderFragment
    HRESULT STDMETHODCALLTYPE Navigate(NavigateDirection direction, IRawElementProviderFragment **out) override {
        *out = nullptr;
        uint64_t id = 0;
        {
            std::lock_guard<std::mutex> lock(shared_->mutex);
            if (!shared_->alive) return UIA_E_ELEMENTNOTAVAILABLE;
            if (shared_->top.empty()) return S_OK;
            if (direction == NavigateDirection_FirstChild) id = shared_->top.front();
            else if (direction == NavigateDirection_LastChild) id = shared_->top.back();
            else return S_OK; // the window finds its parent and siblings
        }
        IRawElementProviderSimple *fragment = make_fragment(shared_, id);
        if (!fragment) return E_OUTOFMEMORY;
        fragment->QueryInterface(IID_IRawElementProviderFragment, (void **)out);
        fragment->Release();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetRuntimeId(SAFEARRAY **out) override {
        *out = nullptr; // a window: UI Automation makes the ID
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_BoundingRectangle(UiaRect *out) override {
        *out = {};
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetEmbeddedFragmentRoots(SAFEARRAY **out) override {
        *out = nullptr;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE SetFocus() override { return S_OK; }
    HRESULT STDMETHODCALLTYPE get_FragmentRoot(IRawElementProviderFragmentRoot **out) override {
        *out = static_cast<IRawElementProviderFragmentRoot *>(this);
        AddRef();
        return S_OK;
    }

    // IRawElementProviderFragmentRoot
    HRESULT STDMETHODCALLTYPE ElementProviderFromPoint(double x, double y, IRawElementProviderFragment **out) override;
    HRESULT STDMETHODCALLTYPE GetFocus(IRawElementProviderFragment **out) override;

private:
    ~Root() = default;
    std::shared_ptr<Shared> shared_;
    LONG refs_ = 1;
};

// A drawn node.
class Fragment final : public IRawElementProviderSimple, public IRawElementProviderFragment, public IInvokeProvider,
                       public IToggleProvider, public IValueProvider, public IRangeValueProvider,
                       public ISelectionItemProvider, public IExpandCollapseProvider, public IScrollItemProvider {
public:
    Fragment(std::shared_ptr<Shared> shared, uint64_t id) : shared_(std::move(shared)), id_(id) {}

    // IUnknown
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (iid == IID_IUnknown || iid == IID_IRawElementProviderSimple) *out = static_cast<IRawElementProviderSimple *>(this);
        else if (iid == IID_IRawElementProviderFragment) *out = static_cast<IRawElementProviderFragment *>(this);
        // the patterns that GetPatternProvider gives out
        else if (iid == IID_IInvokeProvider) *out = static_cast<IInvokeProvider *>(this);
        else if (iid == IID_IToggleProvider) *out = static_cast<IToggleProvider *>(this);
        else if (iid == IID_IValueProvider) *out = static_cast<IValueProvider *>(this);
        else if (iid == IID_IRangeValueProvider) *out = static_cast<IRangeValueProvider *>(this);
        else if (iid == IID_ISelectionItemProvider) *out = static_cast<ISelectionItemProvider *>(this);
        else if (iid == IID_IExpandCollapseProvider) *out = static_cast<IExpandCollapseProvider *>(this);
        else if (iid == IID_IScrollItemProvider) *out = static_cast<IScrollItemProvider *>(this);
        else return E_NOINTERFACE;
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return (ULONG)InterlockedIncrement(&refs_); }
    ULONG STDMETHODCALLTYPE Release() override {
        LONG n = InterlockedDecrement(&refs_);
        if (n == 0) delete this;
        return (ULONG)n;
    }

    // IRawElementProviderSimple
    HRESULT STDMETHODCALLTYPE get_ProviderOptions(ProviderOptions *out) override {
        *out = (ProviderOptions)(ProviderOptions_ServerSideProvider | ProviderOptions_UseComThreading);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetPatternProvider(PATTERNID pattern, IUnknown **out) override {
        *out = nullptr;
        NodeData n;
        if (!copy_node(shared_, id_, n)) return UIA_E_ELEMENTNOTAVAILABLE;
        switch (pattern) {
        case UIA_InvokePatternId:
            if (uses_invoke(n)) *out = static_cast<IInvokeProvider *>(this);
            break;
        case UIA_TogglePatternId:
            if (uses_toggle(n)) *out = static_cast<IToggleProvider *>(this);
            break;
        case UIA_ValuePatternId:
            if (n.value_kind == 1) *out = static_cast<IValueProvider *>(this);
            break;
        case UIA_RangeValuePatternId:
            if (n.value_kind == 2) *out = static_cast<IRangeValueProvider *>(this);
            break;
        case UIA_SelectionItemPatternId:
            if (uses_selection(n)) *out = static_cast<ISelectionItemProvider *>(this);
            break;
        case UIA_ExpandCollapsePatternId:
            if (n.flags & F_EXPANDED_PRESENT) *out = static_cast<IExpandCollapseProvider *>(this);
            break;
        case UIA_ScrollItemPatternId:
            if (n.has(A_SCROLL_INTO_VIEW)) *out = static_cast<IScrollItemProvider *>(this);
            break;
        default:
            break;
        }
        if (*out) (*out)->AddRef();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetPropertyValue(PROPERTYID property, VARIANT *out) override {
        VariantInit(out);
        NodeData n;
        if (!copy_node(shared_, id_, n)) return UIA_E_ELEMENTNOTAVAILABLE;
        HWND canvas;
        uint64_t focused;
        {
            std::lock_guard<std::mutex> lock(shared_->mutex);
            canvas = shared_->canvas;
            focused = shared_->focused;
        }
        switch (property) {
        case UIA_ControlTypePropertyId: *out = variant_int(control_type(n.role)); break;
        case UIA_NamePropertyId: *out = variant_string(n.label); break;
        case UIA_IsControlElementPropertyId: case UIA_IsContentElementPropertyId: *out = variant_bool(true); break;
        case UIA_IsEnabledPropertyId: *out = variant_bool(!(n.flags & F_DISABLED)); break;
        case UIA_IsKeyboardFocusablePropertyId: *out = variant_bool((n.flags & F_FOCUSABLE) != 0); break;
        case UIA_HasKeyboardFocusPropertyId: *out = variant_bool(n.id == focused && GetFocus() == canvas); break;
        case UIA_AutomationIdPropertyId: *out = variant_string(L"fabrum:" + std::to_wstring(n.id)); break;
        case UIA_ClassNamePropertyId: *out = variant_string(L"FabrumNode"); break;
        case UIA_FrameworkIdPropertyId: *out = variant_string(L"Fabrum"); break;
        case UIA_ProviderDescriptionPropertyId: *out = variant_string(L"Fabrum drawn content"); break;
        case UIA_IsOffscreenPropertyId: *out = variant_bool(n.w <= 0 || n.h <= 0); break;
        case UIA_LocalizedControlTypePropertyId:
            if (n.role == ROLE_SWITCH) *out = variant_string(L"switch");
            break;
        case UIA_HeadingLevelPropertyId:
            if (n.role == ROLE_HEADING && n.level > 0) *out = variant_int(80050 + (long)std::min(n.level, 9u));
            break;
        case UIA_HelpTextPropertyId:
            if (n.index >= 0 && n.count >= 0) *out = variant_string(std::to_wstring(n.index + 1) + L" of " + std::to_wstring(n.count));
            else if (n.count >= 0) *out = variant_string(std::to_wstring(n.count) + L" items");
            break;
        case UIA_PositionInSetPropertyId:
            if (n.index >= 0) *out = variant_int(n.index + 1);
            break;
        case UIA_SizeOfSetPropertyId:
            if (n.count >= 0 && n.role != ROLE_LIST) *out = variant_int(n.count);
            break;
        default:
            break;
        }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_HostRawElementProvider(IRawElementProviderSimple **out) override {
        *out = nullptr;
        return S_OK;
    }

    // IRawElementProviderFragment
    HRESULT STDMETHODCALLTYPE Navigate(NavigateDirection direction, IRawElementProviderFragment **out) override {
        *out = nullptr;
        uint64_t target = 0;
        bool to_root = false;
        {
            std::lock_guard<std::mutex> lock(shared_->mutex);
            if (!shared_->alive) return UIA_E_ELEMENTNOTAVAILABLE;
            auto it = shared_->nodes.find(id_);
            if (it == shared_->nodes.end()) return UIA_E_ELEMENTNOTAVAILABLE;
            const NodeData &n = it->second;
            const std::vector<uint64_t> &siblings = n.holder == 0 ? shared_->top : shared_->nodes[n.holder].children;
            auto self = std::find(siblings.begin(), siblings.end(), id_);
            switch (direction) {
            case NavigateDirection_Parent:
                if (n.holder == 0) to_root = true;
                else target = n.holder;
                break;
            case NavigateDirection_NextSibling:
                if (self != siblings.end() && self + 1 != siblings.end()) target = *(self + 1);
                break;
            case NavigateDirection_PreviousSibling:
                if (self != siblings.end() && self != siblings.begin()) target = *(self - 1);
                break;
            case NavigateDirection_FirstChild:
                if (!n.children.empty()) target = n.children.front();
                break;
            case NavigateDirection_LastChild:
                if (!n.children.empty()) target = n.children.back();
                break;
            }
        }
        if (to_root) {
            IRawElementProviderSimple *root = nullptr;
            {
                std::lock_guard<std::mutex> lock(shared_->mutex);
                root = shared_->root;
                if (root) root->AddRef();
            }
            if (root) {
                root->QueryInterface(IID_IRawElementProviderFragment, (void **)out);
                root->Release();
            }
            return S_OK;
        }
        if (!target) return S_OK;
        IRawElementProviderSimple *fragment = make_fragment(shared_, target);
        if (!fragment) return E_OUTOFMEMORY;
        fragment->QueryInterface(IID_IRawElementProviderFragment, (void **)out);
        fragment->Release();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetRuntimeId(SAFEARRAY **out) override {
        int ids[3] = { UiaAppendRuntimeId, (int)(id_ & 0x7fffffff), (int)((id_ >> 31) & 0x7fffffff) };
        SAFEARRAY *array = SafeArrayCreateVector(VT_I4, 0, 3);
        if (!array) return E_OUTOFMEMORY;
        for (LONG i = 0; i < 3; i++) SafeArrayPutElement(array, &i, &ids[i]);
        *out = array;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_BoundingRectangle(UiaRect *out) override {
        *out = {};
        NodeData n;
        HWND window;
        if (!copy_node(shared_, id_, n)) return UIA_E_ELEMENTNOTAVAILABLE;
        {
            std::lock_guard<std::mutex> lock(shared_->mutex);
            window = shared_->window;
        }
        double scale = scale_of(window);
        POINT origin = { 0, 0 };
        ClientToScreen(window, &origin);
        out->left = origin.x + std::floor(n.x * scale + 0.5);
        out->top = origin.y + std::floor(n.y * scale + 0.5);
        out->width = std::floor(n.w * scale + 0.5);
        out->height = std::floor(n.h * scale + 0.5);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetEmbeddedFragmentRoots(SAFEARRAY **out) override {
        *out = nullptr;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE SetFocus() override {
        NodeData n;
        if (!copy_node(shared_, id_, n)) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!(n.flags & F_FOCUSABLE)) return UIA_E_NOTSUPPORTED;
        HWND canvas;
        {
            std::lock_guard<std::mutex> lock(shared_->mutex);
            canvas = shared_->canvas;
        }
        // keyboard focus is on the canvas while a drawn node has focus
        if (canvas && GetFocus() != canvas) ::SetFocus(canvas);
        return perform(shared_, id_, A_FOCUS, 0) ? S_OK : E_FAIL;
    }
    HRESULT STDMETHODCALLTYPE get_FragmentRoot(IRawElementProviderFragmentRoot **out) override {
        *out = nullptr;
        IRawElementProviderSimple *root = nullptr;
        {
            std::lock_guard<std::mutex> lock(shared_->mutex);
            if (!shared_->alive) return UIA_E_ELEMENTNOTAVAILABLE;
            root = shared_->root;
            if (root) root->AddRef();
        }
        if (!root) return UIA_E_ELEMENTNOTAVAILABLE;
        root->QueryInterface(IID_IRawElementProviderFragmentRoot, (void **)out);
        root->Release();
        return S_OK;
    }

    // IInvokeProvider
    HRESULT STDMETHODCALLTYPE Invoke() override { return act(A_PRESS); }

    // IToggleProvider
    HRESULT STDMETHODCALLTYPE Toggle() override { return act(A_PRESS); }
    HRESULT STDMETHODCALLTYPE get_ToggleState(ToggleState *out) override {
        NodeData n;
        if (!copy_node(shared_, id_, n)) return UIA_E_ELEMENTNOTAVAILABLE;
        *out = (n.flags & F_CHECKED) ? ToggleState_On : ToggleState_Off;
        return S_OK;
    }

    // IValueProvider
    HRESULT STDMETHODCALLTYPE SetValue(LPCWSTR) override { return UIA_E_NOTSUPPORTED; }
    HRESULT STDMETHODCALLTYPE get_Value(BSTR *out) override {
        NodeData n;
        if (!copy_node(shared_, id_, n)) return UIA_E_ELEMENTNOTAVAILABLE;
        *out = SysAllocStringLen(n.text.data(), (UINT)n.text.size());
        return *out || n.text.empty() ? S_OK : E_OUTOFMEMORY;
    }
    // IValueProvider and IRangeValueProvider: a text value is read only, a number
    // can be set if the node takes numbers
    HRESULT STDMETHODCALLTYPE get_IsReadOnly(BOOL *out) override {
        NodeData n;
        if (!copy_node(shared_, id_, n)) return UIA_E_ELEMENTNOTAVAILABLE;
        *out = n.value_kind == 2 && n.has(A_SET_VALUE) ? FALSE : TRUE;
        return S_OK;
    }

    // IRangeValueProvider
    HRESULT STDMETHODCALLTYPE SetValue(double value) override {
        NodeData n;
        if (!copy_node(shared_, id_, n)) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!n.has(A_SET_VALUE)) return UIA_E_NOTSUPPORTED;
        if (value < n.min || value > n.max) return E_INVALIDARG;
        return perform(shared_, id_, A_SET_VALUE, value) ? S_OK : E_FAIL;
    }
    HRESULT STDMETHODCALLTYPE get_Value(double *out) override { return number(out, [](const NodeData &n) { return n.now; }); }
    HRESULT STDMETHODCALLTYPE get_Maximum(double *out) override { return number(out, [](const NodeData &n) { return n.max; }); }
    HRESULT STDMETHODCALLTYPE get_Minimum(double *out) override { return number(out, [](const NodeData &n) { return n.min; }); }
    HRESULT STDMETHODCALLTYPE get_LargeChange(double *out) override { return number(out, [](const NodeData &n) { return (n.max - n.min) / 10; }); }
    HRESULT STDMETHODCALLTYPE get_SmallChange(double *out) override { return number(out, [](const NodeData &n) { return (n.max - n.min) / 100; }); }

    // ISelectionItemProvider
    HRESULT STDMETHODCALLTYPE Select() override {
        NodeData n;
        if (!copy_node(shared_, id_, n)) return UIA_E_ELEMENTNOTAVAILABLE;
        if (n.flags & F_SELECTED) return S_OK;
        return act(A_PRESS);
    }
    HRESULT STDMETHODCALLTYPE AddToSelection() override { return UIA_E_NOTSUPPORTED; }
    HRESULT STDMETHODCALLTYPE RemoveFromSelection() override { return UIA_E_NOTSUPPORTED; }
    HRESULT STDMETHODCALLTYPE get_IsSelected(BOOL *out) override {
        NodeData n;
        if (!copy_node(shared_, id_, n)) return UIA_E_ELEMENTNOTAVAILABLE;
        *out = (n.flags & F_SELECTED) ? TRUE : FALSE;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_SelectionContainer(IRawElementProviderSimple **out) override {
        *out = nullptr;
        return S_OK;
    }

    // IExpandCollapseProvider
    HRESULT STDMETHODCALLTYPE Expand() override { return expand(true); }
    HRESULT STDMETHODCALLTYPE Collapse() override { return expand(false); }
    HRESULT STDMETHODCALLTYPE get_ExpandCollapseState(ExpandCollapseState *out) override {
        NodeData n;
        if (!copy_node(shared_, id_, n)) return UIA_E_ELEMENTNOTAVAILABLE;
        *out = (n.flags & F_EXPANDED) ? ExpandCollapseState_Expanded : ExpandCollapseState_Collapsed;
        return S_OK;
    }

    // IScrollItemProvider
    HRESULT STDMETHODCALLTYPE ScrollIntoView() override { return act(A_SCROLL_INTO_VIEW); }

private:
    ~Fragment() = default;

    HRESULT act(Action action) {
        NodeData n;
        if (!copy_node(shared_, id_, n)) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!n.has(action)) return UIA_E_NOTSUPPORTED;
        if (n.flags & F_DISABLED) return UIA_E_ELEMENTNOTENABLED;
        return perform(shared_, id_, action, 0) ? S_OK : E_FAIL;
    }
    HRESULT expand(bool open) {
        NodeData n;
        if (!copy_node(shared_, id_, n)) return UIA_E_ELEMENTNOTAVAILABLE;
        if (((n.flags & F_EXPANDED) != 0) == open) return S_OK;
        return act(A_PRESS);
    }
    template <class F>
    HRESULT number(double *out, F pick) {
        NodeData n;
        if (!copy_node(shared_, id_, n)) return UIA_E_ELEMENTNOTAVAILABLE;
        *out = pick(n);
        return S_OK;
    }

    std::shared_ptr<Shared> shared_;
    uint64_t id_;
    LONG refs_ = 1;
};

IRawElementProviderSimple *make_fragment(const std::shared_ptr<Shared> &shared, uint64_t id) {
    return new (std::nothrow) Fragment(shared, id);
}

// The deepest node that has the point: the last one in document order, as a
// later sibling is drawn over an earlier one.
uint64_t node_at(const std::shared_ptr<Shared> &shared, double sx, double sy) {
    std::lock_guard<std::mutex> lock(shared->mutex);
    if (!shared->alive) return 0;
    POINT p = { (LONG)std::floor(sx), (LONG)std::floor(sy) };
    ScreenToClient(shared->window, &p);
    double scale = scale_of(shared->window);
    double x = p.x / scale, y = p.y / scale;
    uint64_t found = 0;
    for (uint64_t id : shared->order) {
        const NodeData &n = shared->nodes[id];
        if (n.w > 0 && n.h > 0 && x >= n.x && y >= n.y && x < n.x + n.w && y < n.y + n.h) found = id;
    }
    return found;
}

HRESULT Root::ElementProviderFromPoint(double x, double y, IRawElementProviderFragment **out) {
    *out = nullptr;
    uint64_t id = node_at(shared_, x, y);
    if (!id) return S_OK;
    IRawElementProviderSimple *fragment = make_fragment(shared_, id);
    if (!fragment) return E_OUTOFMEMORY;
    fragment->QueryInterface(IID_IRawElementProviderFragment, (void **)out);
    fragment->Release();
    return S_OK;
}

HRESULT Root::GetFocus(IRawElementProviderFragment **out) {
    *out = nullptr;
    uint64_t id;
    {
        std::lock_guard<std::mutex> lock(shared_->mutex);
        if (!shared_->alive) return UIA_E_ELEMENTNOTAVAILABLE;
        id = shared_->focused;
        if (!shared_->nodes.count(id)) id = 0;
    }
    if (!id) return S_OK;
    IRawElementProviderSimple *fragment = make_fragment(shared_, id);
    if (!fragment) return E_OUTOFMEMORY;
    fragment->QueryInterface(IID_IRawElementProviderFragment, (void **)out);
    fragment->Release();
    return S_OK;
}

struct State {
    std::shared_ptr<Shared> shared;
    // Whether this state owns a CoInitializeEx of the thread.
    bool com = false;
};

// What changed for the events of one update.
struct Change {
    uint64_t id;
    PROPERTYID property;
    VARIANT value;
};

}

extern "C" {

// Makes the provider of a window. `window` is the top-level window, whose
// client area the node frames are relative to, and `canvas` the base canvas.
void *fabrum_uia_create(HWND window, HWND canvas, fabrum_uia_host host) {
    // UseComThreading needs an apartment on this thread
    HRESULT init = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
    auto *state = new (std::nothrow) State();
    if (!state) {
        if (SUCCEEDED(init)) CoUninitialize();
        return nullptr;
    }
    // S_OK and S_FALSE both need a CoUninitialize
    state->com = SUCCEEDED(init);
    state->shared = std::make_shared<Shared>();
    state->shared->window = window;
    state->shared->canvas = canvas;
    state->shared->host = host;
    state->shared->root = static_cast<IRawElementProviderSimple *>(new (std::nothrow) Root(state->shared));
    if (!state->shared->root) {
        if (state->com) CoUninitialize();
        delete state;
        return nullptr;
    }
    return state;
}

// The answer to `WM_GETOBJECT` of the canvas. Returns the result for the
// window procedure, or 0 if the message is not for this provider.
LRESULT fabrum_uia_get_object(void *handle, HWND hwnd, WPARAM wparam, LPARAM lparam) {
    auto *state = static_cast<State *>(handle);
    if (!state || (LONG)lparam != (LONG)UiaRootObjectId) return 0;
    IRawElementProviderSimple *root = nullptr;
    bool ask = false;
    fabrum_uia_host host;
    {
        std::lock_guard<std::mutex> lock(state->shared->mutex);
        if (!state->shared->alive) return 0;
        root = state->shared->root;
        if (root) root->AddRef();
        ask = !state->shared->enabled;
        state->shared->enabled = true;
        host = state->shared->host;
    }
    if (!root) return 0;
    // the first query turns the tree on: the first frame after it has nodes
    if (ask) host.state(host.ctx, 1);
    LRESULT result = UiaReturnRawElementProvider(hwnd, wparam, lparam, root);
    root->Release();
    return result;
}

// Takes the tree of a frame. Raises the events for what changed.
void fabrum_uia_update(void *handle, const fabrum_uia_node *in, size_t count, uint64_t focused) {
    auto *state = static_cast<State *>(handle);
    if (!state) return;
    Shared &shared = *state->shared;

    std::unordered_map<uint64_t, NodeData> nodes;
    std::vector<uint64_t> order, top;
    nodes.reserve(count);
    for (size_t i = 0; i < count; i++) {
        const fabrum_uia_node &c = in[i];
        // a native placeholder is a window of UI Automation already
        if (c.role == ROLE_NATIVE || (c.flags & F_DOM_TEXT)) {
            NodeData &placeholder = nodes[c.id];
            placeholder.id = c.id;
            placeholder.role = ROLE_NATIVE;
            auto holder = nodes.find(c.parent);
            placeholder.holder = holder == nodes.end() ? 0 : holder->second.role == ROLE_NATIVE ? holder->second.holder : holder->second.id;
            continue;
        }
        NodeData n;
        n.id = c.id;
        n.parent = c.parent;
        n.role = c.role;
        n.flags = c.flags;
        n.actions = c.actions;
        n.level = c.level;
        n.x = c.x;
        n.y = c.y;
        n.w = c.w;
        n.h = c.h;
        n.index = c.index;
        n.count = c.count;
        n.label = widen(c.label, c.label_len);
        n.value_kind = c.value_kind;
        if (c.value_kind == 1) n.text = widen(c.text, c.text_len);
        n.now = c.now;
        n.min = c.min;
        n.max = c.max;
        auto holder = nodes.find(c.parent);
        n.holder = holder == nodes.end() ? 0 : holder->second.role == ROLE_NATIVE ? holder->second.holder : holder->second.id;
        nodes[c.id] = std::move(n);
        order.push_back(c.id);
    }
    for (uint64_t id : order) {
        NodeData &n = nodes[id];
        if (n.holder == 0) top.push_back(id);
        else nodes[n.holder].children.push_back(id);
    }

    std::vector<Change> changes;
    bool structure = false;
    uint64_t previous_focus = 0;
    {
        std::lock_guard<std::mutex> lock(shared.mutex);
        if (!shared.alive) return;
        if (order != shared.order) structure = true;
        for (uint64_t id : order) {
            const NodeData &n = nodes[id];
            auto old = shared.nodes.find(id);
            if (old == shared.nodes.end()) continue;
            const NodeData &o = old->second;
            if (o.holder != n.holder) structure = true;
            if (o.label != n.label) changes.push_back({ id, UIA_NamePropertyId, variant_string(n.label) });
            if (((o.flags ^ n.flags) & F_DISABLED) != 0) changes.push_back({ id, UIA_IsEnabledPropertyId, variant_bool(!(n.flags & F_DISABLED)) });
            if (((o.flags ^ n.flags) & (F_CHECKED | F_CHECKED_PRESENT)) != 0 && n.role != ROLE_NONE)
                changes.push_back({ id, UIA_ToggleToggleStatePropertyId, variant_int((n.flags & F_CHECKED) ? ToggleState_On : ToggleState_Off) });
            if (((o.flags ^ n.flags) & F_SELECTED) != 0) changes.push_back({ id, UIA_SelectionItemIsSelectedPropertyId, variant_bool((n.flags & F_SELECTED) != 0) });
            if (((o.flags ^ n.flags) & F_EXPANDED) != 0)
                changes.push_back({ id, UIA_ExpandCollapseExpandCollapseStatePropertyId, variant_int((n.flags & F_EXPANDED) ? ExpandCollapseState_Expanded : ExpandCollapseState_Collapsed) });
            if (n.value_kind == 1 && o.text != n.text) changes.push_back({ id, UIA_ValueValuePropertyId, variant_string(n.text) });
            if (n.value_kind == 2 && o.now != n.now) changes.push_back({ id, UIA_RangeValueValuePropertyId, variant_double(n.now) });
        }
        previous_focus = shared.focused;
        shared.nodes = std::move(nodes);
        shared.order = std::move(order);
        shared.top = std::move(top);
        shared.focused = focused;
    }

    if (!UiaClientsAreListening()) {
        for (Change &c : changes) VariantClear(&c.value);
        return;
    }
    IRawElementProviderSimple *root = nullptr;
    {
        std::lock_guard<std::mutex> lock(shared.mutex);
        root = shared.root;
        if (root) root->AddRef();
    }
    if (structure && root) UiaRaiseStructureChangedEvent(root, StructureChangeType_ChildrenInvalidated, nullptr, 0);
    if (root) root->Release();
    for (Change &c : changes) {
        if (IRawElementProviderSimple *fragment = make_fragment(state->shared, c.id)) {
            VARIANT old;
            VariantInit(&old);
            UiaRaiseAutomationPropertyChangedEvent(fragment, c.property, old, c.value);
            fragment->Release();
        }
        VariantClear(&c.value);
    }
    // keyboard focus is on the canvas while a drawn node has it
    if (focused != previous_focus && focused != 0 && GetFocus() == shared.canvas) {
        if (IRawElementProviderSimple *fragment = make_fragment(state->shared, focused)) {
            UiaRaiseAutomationEvent(fragment, UIA_AutomationFocusChangedEventId);
            fragment->Release();
        }
    }
}

// Lets go of the window. Clients that hold a provider get
// `UIA_E_ELEMENTNOTAVAILABLE` from then on.
void fabrum_uia_destroy(void *handle) {
    auto *state = static_cast<State *>(handle);
    if (!state) return;
    IRawElementProviderSimple *root = nullptr;
    HWND canvas = nullptr;
    {
        std::lock_guard<std::mutex> lock(state->shared->mutex);
        state->shared->alive = false;
        state->shared->nodes.clear();
        state->shared->order.clear();
        state->shared->top.clear();
        root = state->shared->root;
        state->shared->root = nullptr;
        canvas = state->shared->canvas;
    }
    if (root) {
        UiaDisconnectProvider(root);
        root->Release();
    }
    if (canvas && IsWindow(canvas)) UiaReturnRawElementProvider(canvas, 0, 0, nullptr);
    if (state->com) CoUninitialize();
    delete state;
}

}
