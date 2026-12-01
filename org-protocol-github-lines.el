;;; org-protocol-github-lines.el --- Open GitHub files and lines in Emacs from your browser  -*- lexical-binding: t; -*-

;; Copyright (C) 2012-2026  Raimon Grau

;; Author: Raimon Grau <raimonster@gmail.com>
;; Keywords: tools, extensions

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <http://www.gnu.org/licenses/>.

;;; Commentary:

;; Browser to Emacs bridge for GitHub.  A userscript adds an "Open in
;; Emacs" button to GitHub comment boxes that sends
;;
;;   org-protocol://github-lines?repo=USER/PROJECT&file=PATH&line=N
;;
;; and this file opens PATH at line N in your local checkout of
;; USER/PROJECT.  Checkouts are found through
;; `org-protocol-github-projects', then `org-protocol-github-project-directories',
;; then the roots project.el already knows about.
;;
;; Setup:
;;
;;   (require 'org-protocol-github-lines)
;;   (setq org-protocol-github-project-directories '("~/src" "~/work"))
;;   (server-start)
;;
;; See README.org for the browser and macOS parts.

;;; Code:
(require 'org-protocol)
(require 'cl-lib)
(require 'project nil t)

(declare-function project-known-project-roots "project" ())

(defgroup org-protocol-github nil
  "Browser to Emacs interface for GitHub."
  :prefix "org-protocol-github-"
  :group 'tools)

(defcustom org-protocol-github-projects nil
  "Map of GitHub projects to directories.
See also `org-protocol-github-project-directories'."
  :group 'org-protocol-github
  :type '(repeat (cons (string :tag "GitHub project name (user/project)")
                       (directory :tag "Project directory"))))

(defcustom org-protocol-github-project-directories (list temporary-file-directory)
  "List of directories where projects are stored.
The first one is also where `github-clone' clones new repositories.
See also `org-protocol-github-projects'."
  :group 'org-protocol-github
  :type '(repeat directory))

(defun org-protocol-github--known-project (project)
  "Return a project.el root whose directory is named PROJECT, or nil."
  (when (fboundp 'project-known-project-roots)
    (cl-loop for root in (project-known-project-roots)
             when (string= project (file-name-nondirectory
                                    (directory-file-name root)))
             return (expand-file-name root))))

(defun org-protocol-github--find-project-directory (user project)
  "Find the github project specified by USER and PROJECT.
If there is no mapping in `org-protocol-github-projects' then
`org-protocol-github-project-directories' is searched for a directory named
after the project, and then the project.el known projects."
  (let ((key (concat user "/" project)))
    (or
     (cdr (assoc key org-protocol-github-projects))
     (cl-loop for d in org-protocol-github-project-directories
              for file-name = (expand-file-name project
                                                (file-name-as-directory d))
              when (file-exists-p file-name)
                return file-name)
     (org-protocol-github--known-project project))))

(defun org-protocol-github--parse-lines (data)
  "Return (USER PROJECT FILE LINE SIDE) from DATA.
DATA is a plist (:repo :file :line :side) from a new-style link, or
the string \"user/project/path/to/file/line\" from an old-style one."
  (if (listp data)
      (let ((repo (split-string (or (plist-get data :repo) "") "/")))
        (list (car repo) (cadr repo)
              (plist-get data :file)
              (plist-get data :line)
              (plist-get data :side)))
    (let ((parts (org-protocol-split-data data t)))
      (list (nth 0 parts) (nth 1 parts)
            (string-join (butlast (nthcdr 2 parts)) "/")
            (car (last parts))
            nil))))

;;;###autoload
(defun org-protocol-github-lines (data)
  "Handle the github-lines protocol.
DATA says which repository, file and line to open; see
`org-protocol-github--parse-lines'."
  (pcase-let* ((`(,user ,project ,file ,line ,side)
                (org-protocol-github--parse-lines data))
               (dir (and user project
                         (org-protocol-github--find-project-directory
                          user project))))
    (unless dir
      (user-error "Project %s/%s not found on local machine" user project))
    (find-file (expand-file-name file dir))
    (when (and line (not (string-empty-p line)))
      (goto-char (point-min))
      (forward-line (1- (string-to-number line))))
    (when (equal side "left")
      (message "Line %s is on the old side of the diff" line))
    (select-frame-set-input-focus (selected-frame)))
  nil)

(defun org-protocol-clone-repo (data server)
  "Clone the repository in DATA from SERVER unless it is already local.
Return the directory it lives in."
  (let* ((content (if (listp data)
                      (split-string (or (plist-get data :repo) "") "/")
                    (org-protocol-split-data data t)))
         (user (car content))
         (project (cadr content))
         (dir (org-protocol-github--find-project-directory user project)))
    (if dir
        (message "repo %s/%s is already in %s" user project dir)
      (org-protocol-github--clone user project server))
    (or dir (format "%s%s/" (file-name-as-directory
                             (car org-protocol-github-project-directories))
                    project))))

(defun org-protocol-github--clone (user project server)
  "Clone USER/PROJECT from SERVER into the first project directory."
  (let ((default-directory (file-name-as-directory
                            (car org-protocol-github-project-directories))))
    (async-shell-command (format "git clone git@%s:%s/%s.git" server user project))))

(defun org-protocol-github-repo (data)
  "Handle the github-clone protocol for DATA."
  (org-protocol-clone-repo data "github.com"))

(defun org-protocol-bitbucket-repo (data)
  "Handle the bitbucket-clone protocol for DATA."
  (org-protocol-clone-repo data "bitbucket.org"))

;;;###autoload
(add-to-list 'org-protocol-protocol-alist
             '("Open files from GitHub."
               :protocol "github-lines"
               :function org-protocol-github-lines))

;;;###autoload
(add-to-list 'org-protocol-protocol-alist
             '("Clone repos from GitHub."
               :protocol "github-clone"
               :function org-protocol-github-repo))

;;;###autoload
(add-to-list 'org-protocol-protocol-alist
             '("Clone repos from Bitbucket."
               :protocol "bitbucket-clone"
               :function org-protocol-bitbucket-repo))

(provide 'org-protocol-github-lines)
;;; org-protocol-github-lines.el ends here
