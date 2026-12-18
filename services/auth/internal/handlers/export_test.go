package handlers

// SetCompare swaps the password comparison so tests can observe it.
func SetCompare(h *AuthHandler, fn func(hash, password []byte) error) {
	h.compare = fn
}
