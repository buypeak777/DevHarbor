package main

import (
	"maps"

	"devharbor/internal/project"
)

func declarations(r project.Report) map[string]string {
	declared := map[string]string{}
	for _, tool := range tools {
		if v := r.Wrappers[tool]; v != "" {
			declared[tool] = "Wrapper " + v
		} else if v := r.Versions[tool]; v != "" {
			declared[tool] = v
		}
	}
	return declared
}

// Apply changed requirements only to the working copy. The saved profile is
// unchanged until the user explicitly accepts the new bindings.
func mergeProfile(saved profile, old, next map[string]string, r project.Report) (profile, []string) {
	draft := profile{Tools: map[string]string{}, Paths: maps.Clone(saved.Paths)}
	maps.Copy(draft.Tools, saved.Tools)
	changes := []string{}
	for _, tool := range tools {
		if next[tool] == old[tool] {
			continue
		}
		changes = append(changes, tool)
		delete(draft.Paths, tool)
		delete(draft.Tools, tool)
		if v := r.Versions[tool]; r.Wrappers[tool] == "" && v != "" {
			draft.Tools[tool] = v
		}
	}
	return draft, changes
}
