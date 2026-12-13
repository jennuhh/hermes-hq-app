using System.Text.Json;
using System.Text.Json.Nodes;

namespace Hermes.Core.Browser;

/// drive_preview and annotate_preview use a fixed set of commands. No gateway-provided expressions,
/// session metadata or vault secrets cross into the page. Browser history is handled by the native host.
public static class PreviewActions
{
    public static string? Script(JsonObject input, string address)
    {
        if (input.Str("action") is not ("elements" or "click" or "hover" or "type" or "press" or "scroll"
            or "pin" or "unpin" or "hold" or "strobe")) return null;
        var payload = new JsonObject();
        foreach (var key in new[] { "action", "ref", "selector", "text", "key", "max", "submit", "amount", "to", "allow_shortcut" })
            if (input.Get(key) is JsonValue v) payload[key] = v.DeepClone();
        return Body + "(" + payload.ToJsonString() + "," + JsonSerializer.Serialize(address) + ")";
    }

    private const string Body = """
        ((a, url) => {
          const fail = error => ({ success:false, error });
          if (location.href !== url) return fail('The page changed. Inspect it again.');
          try {
            const controls = 'a[href],button,input,textarea,select,summary,[role=button],[role=link],[contenteditable=true],[tabindex]';
            const visible = el => el.getClientRects().length && el.checkVisibility?.() !== false && !el.closest('[inert],[aria-hidden=true]');
            const state = window.__hqPreviewActions ??= { ids:new WeakMap(), next:0, marks:new Map() };
            const ref = el => {
              if (!state.ids.has(el)) state.ids.set(el,'el-' + ++state.next);
              return state.ids.get(el);
            };
            const items = Array.from(document.querySelectorAll(controls)).filter(visible);
            const inspect = () => ({
              success:true, url, title:document.title,
              elements:items.slice(0,Math.max(1, Math.min(200, a.max ?? 80))).map(el => ({
                ref:ref(el), role:el.getAttribute('role') || el.localName,
                label:(el.getAttribute('aria-label') || el.innerText || el.placeholder || el.title || el.name || '').trim().slice(0,100),
                disabled:!!el.disabled
              }))
            });
            const clear = el => { state.marks.get(el)?.remove(); state.marks.delete(el); };
            const mark = (el,label) => {
              clear(el);
              const box = document.createElement('div');
              box.style.cssText='pointer-events:none;position:fixed;z-index:2147483647;outline:2px solid #df248b;border-radius:4px';
              const tag = document.createElement('span');
              tag.textContent = String(label || '').slice(0,60);
              tag.style.cssText='position:absolute;bottom:100%;left:0;background:#a31566;color:white;font:12px system-ui;padding:2px 4px;white-space:nowrap';
              if(tag.textContent) box.appendChild(tag);
              document.documentElement.appendChild(box);
              state.marks.set(el,box);
            };
            state.update ??= () => {
              for (const [el,box] of state.marks) {
                if (!el.isConnected) { clear(el); continue; }
                const r = el.getBoundingClientRect();
                Object.assign(box.style,{left:r.left+'px', top:r.top+'px', width:r.width+'px', height:r.height+'px'});
              }
            };
            document.addEventListener('scroll',state.update,true);
            window.addEventListener('resize',state.update);
            const el = a.ref ? items.find(node => state.ids.get(node) === a.ref) :
              a.selector ? document.querySelector(a.selector) : null;
            if ((a.ref || a.selector) && (!el || !visible(el))) return fail('Target not found. Inspect the page again.');
            switch (a.action) {
              case 'elements': return inspect();
              case 'scroll':
                if (a.to) window.scrollTo(0,a.to === 'top' ? 0 : document.documentElement.scrollHeight);
                else window.scrollBy(0,Number(a.amount ?? innerHeight * 0.8));
                return inspect();
              case 'hold':
              case 'strobe':
                for (const item of items.slice(0,80)) {
                  if (state.marks.has(item)) continue;
                  mark(item,ref(item));
                  const box = state.marks.get(item);
                  if(a.action === 'strobe') setTimeout(() => { if(state.marks.get(item) === box) clear(item); },900);
                }
                state.update();
                return inspect();
              case 'unpin':
                if (el) clear(el); else for (const node of state.marks.keys()) clear(node);
                return { success:true };
              case 'press': {
                const target = el || document.activeElement;
                if (!target || !a.key || (a.key.length === 1 && !a.allow_shortcut && target.matches('body,html')))
                  return fail('Provide an input target for the key.');
                for (const event of ['keydown','keyup'])
                  target.dispatchEvent(new KeyboardEvent(event,{key:a.key,bubbles:true,cancelable:true}));
                return inspect();
              }
            }
            if (!el || el.disabled) return fail('Choose an enabled element.');
            el.scrollIntoView({block:'nearest'});
            if (a.action === 'pin') { mark(el,a.text); state.update(); return {success:true}; }
            el.animate?.([{outline:'3px solid #df248b'},{outline:'3px solid transparent'}], 750);
            if (a.action === 'hover') el.dispatchEvent(new MouseEvent('mouseover',{bubbles:true}));
            if (a.action === 'click') el.click();
            if (a.action === 'type') {
              if (el.readOnly || !el.matches('textarea,input:not([type=password],[type=file],[type=hidden])'))
                return fail('Select a writable text field.');
              el.focus();
              const proto = el.localName === 'textarea' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
              Object.getOwnPropertyDescriptor(proto,'value').set.call(el,a.text ?? '');
              for (const event of ['input','change']) el.dispatchEvent(new Event(event,{bubbles:true}));
              if (a.submit) el.form?.requestSubmit();
            }
            return inspect();
          } catch { return fail('Could not perform the requested action on this page.'); }
        })
        """;
}
