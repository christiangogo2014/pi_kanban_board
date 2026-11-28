import { useEffect, useState } from 'react'
import { Modal, Button, Form } from 'react-bootstrap'
import { api } from '../api.js'

// Board + column picker for moving one or many cards to another board.
// Session cards also relocate their pi session file to the target board's
// project folder, so the conversation "moves" in pi as well (`pi -r` lists it
// under the new project).
//
// Usage: <MoveCardModal cards={[card]} … /> (single) or
//       <MoveCardModal cards={selectedCards} … /> (bulk). The legacy single
//       `card` prop is still accepted and wrapped for compatibility.
export default function MoveCardModal({ card, cards, sourceBoardId, onClose, onMoved }) {
  const moving = cards || (card ? [card] : [])
  const [boards, setBoards] = useState([])
  // The source board is preselected: bulk moves can also reorder cards
  // between columns of the SAME board.
  const [boardId, setBoardId] = useState(String(sourceBoardId))
  const [columns, setColumns] = useState([])
  const [columnId, setColumnId] = useState('')
  const [error, setError] = useState(null)
  const [busy, setBusy] = useState(false)
  const crossBoard = Number(boardId) !== Number(sourceBoardId)

  useEffect(() => { api.boards().then(setBoards).catch(alert) }, [])

  useEffect(() => {
    if (!boardId) { setColumns([]); setColumnId(''); return }
    api.board(boardId).then((b) => {
      setColumns(b.columns)
      setColumnId(b.columns[0]?.id ?? '')
    }).catch(alert)
  }, [boardId])

  const move = async (e) => {
    e.preventDefault()
    if (!boardId || !columnId || busy) return
    setBusy(true)
    setError(null)
    try {
      const failed = []
      await Promise.all(moving.map(async (c) => {
        try {
          await api.moveCard(sourceBoardId, c.pi_id, Number(columnId), null, Number(boardId))
        } catch {
          failed.push(c)
        }
      }))
      if (failed.length) {
        setError(`Failed to move ${failed.length} card(s); they stay on this board.`)
        setBusy(false)
        return
      }
      onMoved()
    } catch (err) {
      setError(err.message)
      setBusy(false)
    }
  }

  return (
    <Modal show centered onHide={busy ? undefined : onClose}>
      <Form onSubmit={move}>
        <Modal.Header closeButton>
          <Modal.Title>
            {moving.length > 1 ? `Move ${moving.length} cards to…` : 'Move to…'}
          </Modal.Title>
        </Modal.Header>
        <Modal.Body>
          <Form.Group className="mb-3">
            <Form.Label>Board</Form.Label>
            <Form.Select value={boardId} onChange={(e) => setBoardId(e.target.value)} required>
              {boards.map((b) => (
                <option key={b.id} value={b.id}>
                  {b.short_path && b.short_path !== '~' ? `${b.short_path} — ` : ''}{b.name}
                </option>
              ))}
            </Form.Select>
            <Form.Text muted>
              {crossBoard
                ? "Pick another board to move the cards there."
                : "Current board selected — the cards will move between columns."}
            </Form.Text>
          </Form.Group>
          <Form.Group className="mb-3">
            <Form.Label>Column</Form.Label>
            <Form.Select value={columnId} onChange={(e) => setColumnId(e.target.value)} required
                         disabled={!columns.length}>
              <option value="">Select a column…</option>
              {columns.map((c) => (
                <option key={c.id} value={c.id}>{c.title}</option>
              ))}
            </Form.Select>
          </Form.Group>
          {crossBoard && moving.some((c) => c.kind !== 'manual') && (
            <p className="text-body-secondary small mb-0">
              Session conversations move to the new project too: the card AND its pi
              session file are relocated, so <code>pi -r</code> will list them under
              the new project directory. Avoid moving sessions that are currently
              open in pi.
            </p>
          )}
          {error && <div className="alert alert-danger mt-3 mb-0 py-2">{error}</div>}
        </Modal.Body>
        <Modal.Footer>
          <Button variant="secondary" onClick={onClose} disabled={busy}>Cancel</Button>
          <Button variant="primary" type="submit" disabled={!boardId || !columnId || busy}>
            {busy ? 'Moving…' : `Move ${moving.length > 1 ? moving.length : ''}`}
          </Button>
        </Modal.Footer>
      </Form>
    </Modal>
  )
}
