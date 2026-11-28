// Kanban card for both card kinds:
// - automated: a pi coding-agent session (robot icon)
// - manual: a user-created task (person icon), editable inline via double click
import { useState } from 'react'
import { Dropdown } from 'react-bootstrap'
import { fmtDate } from '../fmt.js'

export default function SessionCard({ session, onDelete, onEdit, onMoveToBoard,
                                      selectable, selected, onToggleSelect }) {
  const [editing, setEditing] = useState(false)
  const [title, setTitle] = useState(session.title || '')
  const isSel = selectable && selected

  // Selection checkbox (bulk actions mode). Toggling must not trigger the
  // card click (session modal) or the drag handle.
  const checkbox = selectable && (
    <input type="checkbox" className="form-check-input mt-1" checked={!!selected}
           title={selected ? 'Unselect' : 'Select'}
           onClick={(e) => e.stopPropagation()}
           onChange={(e) => onToggleSelect(session.pi_id, e.target.checked)} />
  )

  const cardMenu = (
    <Dropdown onClick={(e) => e.stopPropagation()} className="ms-auto">
      <Dropdown.Toggle variant="link" size="sm" className="p-0 text-body-tertiary"
                       title="Card actions">
        <i className="bi bi-three-dots-vertical" />
      </Dropdown.Toggle>
      <Dropdown.Menu>
        <Dropdown.Item onClick={() => onMoveToBoard(session)}>
          <i className="bi bi-box-arrow-in-right me-2" />Move to…
        </Dropdown.Item>
      </Dropdown.Menu>
    </Dropdown>
  )

  if (session.kind === 'manual') {
    const save = () => {
      setEditing(false)
      const next = title.trim()
      if (!next || next === session.title) return
      onEdit(session.pi_id, next)
    }
    return (
      <div className={`session-card session-card-manual${isSel ? " card-selected" : ""}`}
           onDoubleClick={() => !selectable && setEditing(true)}>
        <div className="d-flex align-items-start gap-2">
          {checkbox}
          <i className="bi bi-person-arms-up text-body-secondary mt-1" title="Manual task" />
          <div className="fw-semibold text-wrap flex-grow-1">
            {editing ? (
              <form onSubmit={(e) => { e.preventDefault(); save() }}>
                <input className="form-control form-control-sm" value={title} autoFocus
                       onBlur={save}
                       onChange={(e) => setTitle(e.target.value)}
                       onKeyDown={(e) => { e.stopPropagation(); if (e.key === 'Escape') setEditing(false) }} />
              </form>
            ) : session.title}
          </div>
          <span className="badge text-bg-warning-subtle mt-1">Manual</span>
          {cardMenu}
          <button className="btn btn-sm p-0 text-body-tertiary" title="Delete task"
                  onClick={(e) => { e.stopPropagation(); if (confirm('Delete this task?')) onDelete() }}>
            <i className="bi bi-x-lg small" />
          </button>
        </div>
      </div>
    )
  }

  return (
    <div className={`session-card${isSel ? " card-selected" : ""}`}>
      <div className="fw-semibold text-wrap">
        {checkbox}
        <i className="bi bi-robot me-1 text-body-secondary" title="Automated task (pi session)" />
        {session.name || session.preview || session.pi_id.slice(0, 8)}
      </div>
      {session.name && session.preview && (
        <div className="text-body-secondary small text-truncate">{session.preview}</div>
      )}
      <div className="d-flex align-items-center gap-2 mt-2 card-meta small flex-wrap">
        <span className="badge text-bg-dark-subtle">{session.model || '—'}</span>
        <span className="text-body-secondary text-nowrap" title={fmtDate(session.updated_at_session)}>
          <i className="bi bi-clock me-1" />{fmtDate(session.updated_at_session)}
        </span>
        {session.cost > 0 && <span className="badge text-bg-success-subtle">${session.cost.toFixed(4)}</span>}
        <span className="ms-auto flex-shrink-0">{cardMenu}</span>
      </div>
    </div>
  )
}
