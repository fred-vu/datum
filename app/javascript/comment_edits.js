// A page's activity list is loaded again whenever something in it changes. A
// comment open for editing in it stays as it is, never taken out of the page,
// so its text, the cursor and undo stay too: the new list is put around it.
const EDITED = "turbo-frame.comment:has(form.comment-form)"

// A post replaces the box, a save replaces the comment. Turbo can already
// have blurred the submit button by disabling it while the answer is on its way.
document.addEventListener("turbo:before-stream-render", event => {
  const stream = event.target
  if (stream.action !== "replace") return
  const [ target ] = stream.targetElements
  if (!target?.matches(`form.comment-form, ${EDITED}`)) return
  const { render } = event.detail
  event.detail.render = async message => {
    const lost = document.activeElement === document.body || target.contains(document.activeElement)
    await render(message)
    if (lost) restoreFocus(target.id)
  }
})

// Look up the comment again: the activity list can reload as the edit closes.
// If the member has moved on, leave the focus where they put it.
function restoreFocus(id) {
  const focus = () => {
    if (document.activeElement !== document.body) return
    const target = document.getElementById(id)
    if (target?.matches("form.comment-form") && !target.querySelector("[role=alert]")) {
      const editor = target.querySelector("lexxy-editor")
      if (editor.editor) editor.querySelector("[contenteditable]")?.focus()
      else editor.addEventListener("lexxy:initialize", focus, { once: true })
    } else if (target?.matches("turbo-frame.comment") && !target.matches(EDITED)) {
      target.querySelector(".comment__actions a")?.focus()
    }
  }
  requestAnimationFrame(focus)
}

document.addEventListener("turbo:before-frame-render", event => {
  const list = event.target
  const { render } = event.detail
  // Cancel puts the comment back in its own frame.
  if (list.matches(EDITED)) {
    event.detail.render = (current, next) => {
      const focused = current.contains(document.activeElement)
      render(current, next)
      if (focused) restoreFocus(current.id)
    }
    return
  }
  if (!list.id.startsWith("activity_list_")) return
  event.detail.render = (current, next) => {
    const edit = current.querySelector(".comment__actions a:focus")?.closest("turbo-frame.comment")
    const edited = [ ...current.querySelectorAll(EDITED) ].map(comment => comment.id)
    if (!edited.length) render(current, next)
    // One further down than the new list goes: the list as it is, until then.
    else if (edited.some(id => !within(next, id))) return whenEdited(list, () => list.reload())
    else around(current, next, edited)
    if (edit) restoreFocus(edit.id)
  }
})

const within = (place, id) => place.querySelector(`#${CSS.escape(id)}`)

// Makes current's children those of next, except the edited comments and what holds them.
function around(current, next, edited) {
  const kept = [ ...current.children ].map(child => {
    const ids = edited.filter(id => child.id === id || within(child, id))
    return ids.length && { child, ids, to: [ ...next.children ].find(other => other.id === ids[0] || within(other, ids[0])) }
  }).filter(Boolean)
  const stay = kept.map(({ child }) => child)
  ;[ ...current.childNodes ].forEach(node => { if (!stay.includes(node)) node.remove() })
  for (const node of [ ...next.childNodes ]) {
    const place = kept.find(({ to }) => to === node)
    if (!place) current.insertBefore(node, kept.find(({ passed }) => !passed)?.child || null)
    else {
      place.passed = true
      if (!edited.includes(place.child.id)) around(place.child, node, place.ids)
    }
  }
}

const waiting = new WeakSet()

function whenEdited(list, then) {
  if (waiting.has(list)) return
  waiting.add(list)
  const observer = new MutationObserver(() => {
    if (list.querySelector(EDITED)) return
    observer.disconnect()
    waiting.delete(list)
    then()
  })
  observer.observe(list, { childList: true, subtree: true })
}
