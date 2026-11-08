;;; calendar.el --- Desktop calendar backed by Org -*- lexical-binding: t; -*-

(require 'calfw-org)
(require 'async)

;; Org declares these dynamically scoped parameters without initial values.
;; Repeat the declarations in this lexical-binding file for the date prompt.
(defvar org-time-was-given)
(defvar org-end-time-was-given)

(defconst my/calendar-library-file (or load-file-name buffer-file-name))
(defvar my/calendar-cache (make-hash-table :test #'equal))
(defvar my/calendar-process nil)
(defvar my/calendar-request nil)
(defvar my/calendar-status "")
(defvar my/calendar-generation 0)
(defvar my/calendar-validations (make-hash-table :test #'equal))
(defvar my/calendar-queue nil)
(defvar my/calendar-visible-key nil)
(defvar my/calendar-preload-timer nil)
(defvar my/calendar-save-timer nil)
(defvar my/calendar-cache-directory
  (expand-file-name "cache/calendar-months/" user-emacs-directory))
(defvar my/calendar-index-file
  (expand-file-name "cache/calendar-index.eld" user-emacs-directory))

(defun my/calendar-file-records (file)
  "Read date bounds, repeaters and planning flags once from FILE."
  (with-temp-buffer
    (let ((existing (get-file-buffer file)))
      (if existing
          (insert (with-current-buffer existing
                    (save-restriction (widen) (buffer-string))))
        (insert-file-contents file)))
    (goto-char (point-min))
    (if (search-forward "<%%(" nil t) :diary
      (let (records)
        (goto-char (point-min))
        (while (re-search-forward org-ts-regexp nil t)
          (let* ((stamp (match-string 0))
                 (start (org-time-string-to-absolute stamp))
                 (planning (string-match-p
                            "\\(?:SCHEDULED\\|DEADLINE\\):"
                            (buffer-substring (line-beginning-position) (point))))
                 (repeat (string-match-p "[.+]\\{1,2\\}[0-9]+[hdwmy]" stamp))
                 (range-end
                  (when (looking-at (concat "--\\(" org-ts-regexp "\\)"))
                    (org-time-string-to-absolute (match-string 1)))))
            (push (list start range-end repeat planning) records)))
        records))))

(defun my/calendar-relevant-records-p (records begin end)
  "Keep relevant dates, overdue planning, repeaters and spanning ranges."
  (or (eq records :diary)
      (seq-some (lambda (record)
                  (pcase-let ((`(,start ,last ,repeat ,planning) record))
                    (and (<= start end)
                         (or (>= start begin) planning repeat
                             (and last (>= last begin)))))) records)))

(defun my/calendar-index-load ()
  "Read the date index, rebuilding it if missing or corrupt."
  (or (condition-case nil
          (with-temp-buffer
            (insert-file-contents my/calendar-index-file)
            (let ((data (read (current-buffer))))
              (when (and (memq (car data) '(1 2)) (hash-table-p (cadr data)))
                (cadr data))))
        (error nil))
      (make-hash-table :test #'equal)))

(defun my/calendar-index-save (index)
  "Atomically save INDEX so interrupted workers cannot corrupt it."
  (let ((directory (file-name-directory my/calendar-index-file)))
    (make-directory directory t)
    (let ((temporary (make-temp-file (expand-file-name "calendar-index-" directory))))
      (unwind-protect
          (progn
            (with-temp-file temporary
              (let ((print-length nil) (print-level nil))
                (prin1 (list 2 index) (current-buffer))))
            (rename-file temporary my/calendar-index-file t))
        (when (file-exists-p temporary) (delete-file temporary))))))

(defun my/calendar-portable-data (value)
  "Convert VALUE to readable data with file positions instead of markers."
  (cond
   ((stringp value)
    (let* ((marker (or (get-text-property 0 'org-hd-marker value)
                       (get-text-property 0 'org-marker value)))
           (file (and (markerp marker) (marker-buffer marker)
                      (buffer-file-name (marker-buffer marker)))))
      (propertize (substring-no-properties value)
                  'cfw:org-file file
                  'cfw:org-h-beg (and file (marker-position marker))
                  'time-of-day (get-text-property 0 'time-of-day value)
                  'keymap calfw-org-text-keymap)))
   ((consp value)
    (cons (my/calendar-portable-data (car value))
          (my/calendar-portable-data (cdr value))))
   (t value)))

(defun my/calendar-month-file (key)
  "Return the persistent cache path for KEY."
  (expand-file-name (concat (secure-hash 'sha256 (prin1-to-string key)) ".eld")
                    my/calendar-cache-directory))

(defun my/calendar-month-save (key data)
  "Persist complete month DATA, including its editing links."
  (make-directory my/calendar-cache-directory t)
  (let ((temporary (make-temp-file
                    (expand-file-name "month-" my/calendar-cache-directory))))
    (unwind-protect
        (progn
          (with-temp-file temporary
            (let ((print-length nil) (print-level nil))
              (prin1 (list 1 key data) (current-buffer))))
          (rename-file temporary (my/calendar-month-file key) t))
      (when (file-exists-p temporary) (delete-file temporary)))))

(defun my/calendar-month-load (key)
  "Restore month KEY without opening any agenda files."
  (condition-case nil
      (with-temp-buffer
        (insert-file-contents (my/calendar-month-file key))
        (let ((entry (read (current-buffer))))
          (if (and (eq (car entry) 1) (equal key (cadr entry)))
              (nth 2 entry) :missing)))
    (error :missing)))

(defun my/calendar-worker (files begin end modified &optional key)
  "Update only changed files and reuse each file's computed month data."
  (condition-case err
      (progn
        (setq modified (seq-filter (lambda (entry) (member (car entry) files)) modified))
        (dolist (entry modified)
          (with-current-buffer (find-file-noselect (car entry))
            (erase-buffer)
            (insert (cdr entry))))
        (let* ((index (my/calendar-index-load))
               (first (calendar-absolute-from-gregorian begin))
               (last (calendar-absolute-from-gregorian end))
               ;; Overdue items and repeaters depend on today's date as well.
               (range (list begin end (calendar-current-date)))
               changed contents periods)
          (dolist (file files)
            (let* ((attributes (file-attributes file))
                   (signature (list (file-attribute-modification-time attributes)
                                    (file-attribute-size attributes)))
                   (cached (gethash file index))
                   (dirty (assoc file modified))
                   (same (and (not dirty) (equal signature (car cached))))
                   (records (if same (cadr cached) (my/calendar-file-records file)))
                   (ranges (and same
                                (seq-filter
                                 (lambda (entry)
                                   (equal (nth 2 (car entry)) (calendar-current-date)))
                                 (nth 2 cached)))))
              (when (and same (not (equal ranges (nth 2 cached))))
                (setq changed t))
              (when (my/calendar-relevant-records-p records first last)
                (let* ((hit (assoc range ranges))
                       (data (if hit (cdr hit)
                               (my/calendar-portable-data
                                (calfw-org--schedule-period-to-calendar
                                 (list file) begin end)))))
                  (unless hit
                    (push (cons range data) ranges)
                    (setq changed t))
                  (dolist (row data)
                    (if (eq (car row) 'periods)
                        (setq periods (append periods (cdr row)))
                      (setq contents (calfw--contents-add
                                      (car row) (cdr row) contents))))))
              (unless dirty
                (unless same (setq changed t))
                (puthash file (list signature records ranges) index))))
          (when changed (my/calendar-index-save index))
          (let ((data (append contents (list (cons 'periods periods)))))
            ;; Unsaved snapshots are visible in this session but never become
            ;; the on-disk snapshot shown at the next Emacs startup.
            (when (and key (null modified)) (my/calendar-month-save key data))
            (list :ok
                  (base64-encode-string
                   (encode-coding-string (prin1-to-string data) 'utf-8-unix) t)))))
    (error (list :error (error-message-string err)))))

(defun my/calendar-key (begin end)
  (list begin end (calendar-current-date) (copy-tree org-agenda-files)))

(defun my/calendar-needs-refresh-p (key)
  (let ((validation (gethash key my/calendar-validations)))
    (not (and validation (= (car validation) my/calendar-generation)
              (< (- (float-time) (cdr validation)) 60)))))

(defun my/calendar-start-next ()
  "Run queued work without interrupting an already loading month."
  (unless (process-live-p my/calendar-process)
    (when-let* ((key (pop my/calendar-queue)))
      (let* ((begin (nth 0 key)) (end (nth 1 key)) (files (nth 3 key))
             (generation my/calendar-generation)
             (modified
              (delq nil
                    (mapcar
                     (lambda (buffer)
                       (with-current-buffer buffer
                         (when (and buffer-file-name (derived-mode-p 'org-mode)
                                    (buffer-modified-p))
                           (cons buffer-file-name
                                 (save-restriction (widen) (buffer-string))))))
                     (buffer-list)))))
        (setq my/calendar-request key)
        (setq my/calendar-process
              (async-start
               `(lambda ()
                  (setq load-path ',load-path)
                  (load ,my/calendar-library-file nil t)
                  (setq my/calendar-index-file ,my/calendar-index-file
                        my/calendar-cache-directory ,my/calendar-cache-directory)
                  (let ((org-agenda-files ',files))
                    (my/calendar-worker (org-agenda-files nil 'ifmode)
                                        ',begin ',end ',modified ',key)))
               (lambda (result)
                 (setq my/calendar-process nil my/calendar-request nil)
                 (when (eq (car result) :ok)
                   (puthash key
                            (read (decode-coding-string
                                   (base64-decode-string (cadr result)) 'utf-8-unix))
                            my/calendar-cache))
                 ;; On error, keep the last good view and back off until the
                 ;; next periodic refresh or an explicit press of g.
                 (puthash key (cons generation (float-time)) my/calendar-validations)
                 (when (equal key my/calendar-visible-key)
                   (setq my/calendar-status
                         (if (eq (car result) :ok) ""
                           (concat "  ·  Aktualisierung fehlgeschlagen: " (cadr result))))
                   (when-let* ((buffer (get-buffer calfw-calendar-buffer-name)))
                     (with-current-buffer buffer (calfw-refresh-calendar-buffer))))
                 (my/calendar-start-next))))))))

(defun my/calendar-request-data (key &optional priority)
  (when (and (my/calendar-needs-refresh-p key)
             (not (equal key my/calendar-request))
             (not (member key my/calendar-queue)))
    (setq my/calendar-queue
          (if priority (cons key my/calendar-queue)
            (append my/calendar-queue (list key))))
    (my/calendar-start-next)))

(defun my/calendar-month-range (date offset)
  "Return the exact Monday-to-Sunday month grid around DATE plus OFFSET."
  (let ((month (calendar-extract-month date)) (year (calendar-extract-year date)))
    (calendar-increment-month month year offset)
    (cons (calfw-week-begin-date (list month 1 year))
          (calfw-week-end-date
           (list month (calendar-last-day-of-month month year) year)))))

(defun my/calendar-preload (&optional date)
  "Prepare the current and adjacent months before the user opens them."
  (interactive)
  (when my/calendar-visible-key
    (setq my/calendar-visible-key
          (my/calendar-key (nth 0 my/calendar-visible-key) (nth 1 my/calendar-visible-key)))
    (my/calendar-request-data my/calendar-visible-key t))
  (dolist (offset '(0 1 -1))
    (let* ((range (my/calendar-month-range (or date (calendar-current-date)) offset))
           (key (my/calendar-key (car range) (cdr range))))
      (when (eq (gethash key my/calendar-cache :missing) :missing)
        (let ((saved (my/calendar-month-load key)))
          (unless (eq saved :missing) (puthash key saved my/calendar-cache))))
      (my/calendar-request-data key))))

(defun my/calendar-data (begin end)
  "Display a cached month immediately while checking changes in the background."
  (let* ((key (my/calendar-key begin end))
         (data (gethash key my/calendar-cache :missing)))
    (setq my/calendar-visible-key key)
    (when (eq data :missing)
      (setq data (my/calendar-month-load key))
      (unless (eq data :missing) (puthash key data my/calendar-cache)))
    (setq my/calendar-status (if (eq data :missing) "  ·  Termine werden geladen …" ""))
    (my/calendar-request-data key t)
    ;; The midpoint lies in the focused month even if its grid starts in the
    ;; previous one. Navigating also warms the next month before another click.
    (my/calendar-preload (calfw-date-after begin 14))
    (unless (eq data :missing) data)))

(defun my/calendar-note-save ()
  "Refresh changed Org files after saving, rather than on the next click."
  (when (derived-mode-p 'org-mode)
    (cl-incf my/calendar-generation)
    (when (timerp my/calendar-save-timer) (cancel-timer my/calendar-save-timer))
    (setq my/calendar-save-timer
          (run-with-idle-timer 0.2 nil #'my/calendar-preload))))

(defvar-local my/calendar-selected-date nil
  "Last selected day, retained when clicking the toolbar.")

(defun my/calendar-remember-date ()
  "Remember a selected day without treating toolbar buttons as dates."
  (when-let* ((date (get-text-property (point) 'cfw:date)))
    (setq my/calendar-selected-date date)))

(setq calendar-week-start-day 1
      calfw-week-days-list '(1 2 3 4 5 6 0)
      calendar-day-name-array
      ["Sonntag" "Montag" "Dienstag" "Mittwoch" "Donnerstag" "Freitag" "Samstag"]
      calendar-month-name-array
      ["Januar" "Februar" "März" "April" "Mai" "Juni"
       "Juli" "August" "September" "Oktober" "November" "Dezember"]
      calfw-fchar-vertical-line ?│
      calfw-fchar-horizontal-line ?─
      calfw-fchar-junction ?┼
      calfw-fchar-top-left-corner ?┌
      calfw-fchar-top-right-corner ?┐
      calfw-fchar-left-junction ?├
      calfw-fchar-right-junction ?┤
      calfw-fchar-top-junction ?┬)

;; Use the active Emacs theme for colours, including light themes.
(custom-set-faces
 '(calfw-title-face ((t (:inherit font-lock-function-name-face :height 1.3 :weight bold))))
 '(calfw-header-face ((t (:inherit mode-line :weight bold))))
 '(calfw-grid-face ((t (:inherit shadow))))
 '(calfw-default-content-face ((t (:inherit default))))
 '(calfw-day-title-face ((t (:inherit default :weight bold))))
 '(calfw-default-day-face ((t (:inherit calfw-day-title-face))))
 '(calfw-saturday-face ((t (:inherit font-lock-comment-face :weight bold))))
 '(calfw-sunday-face ((t (:inherit font-lock-comment-face :weight bold))))
 '(calfw-today-title-face ((t (:inherit highlight :weight bold))))
 '(calfw-today-face ((t (:inherit hl-line))))
 '(calfw-toolbar-face ((t (:inherit default))))
 '(calfw-toolbar-button-on-face ((t (:inherit highlight :weight bold))))
 '(calfw-toolbar-button-off-face ((t (:inherit font-lock-keyword-face)))))

(defun my/calendar-refresh ()
  "Refresh an open month view after capturing an appointment."
  (interactive)
  (when-let* ((buffer (get-buffer calfw-calendar-buffer-name)))
    (cl-incf my/calendar-generation)
    (with-current-buffer buffer
      (when (calfw-cp-get-component)
        (calfw-refresh-calendar-buffer)))))

(defun my/calendar-new-event ()
  "Capture an appointment in the journal file of its final chosen date."
  (interactive)
  (require 'org-journal)
  (let* ((date (or (get-text-property (point) 'cfw:date)
                   my/calendar-selected-date
                   (calendar-current-date)))
         (org-overriding-default-time (calfw-calendar-to-emacs date))
         (org-time-was-given nil)
         (org-end-time-was-given nil)
         (time (org-read-date nil t nil "Termin: Datum und optional Uhrzeit: "))
         (stamp (with-temp-buffer
                  (org-insert-timestamp time org-time-was-given nil nil nil
                                        (list org-end-time-was-given))))
         (file (expand-file-name (format-time-string org-journal-file-format time)
                                 org-journal-dir))
         (org-capture-templates
          `(("K" "Termin" entry
             (file+function ,file my/calendar-journal-target)
             ,(concat "* %^{Termin}\n" stamp "\n%?\n")
             :my/calendar-time ,time
             :empty-lines 1
             :after-finalize my/calendar-refresh))))
    (make-directory org-journal-dir t)
    (org-capture nil "K")))

(defun my/calendar-journal-target ()
  "Prepare an empty daily journal using the existing Org Journal date header."
  (widen)
  (when (bound-and-true-p view-mode) (view-mode -1))
  (when (and buffer-read-only (file-writable-p buffer-file-name))
    (read-only-mode -1))
  (when (zerop (buffer-size))
    (let* ((time (org-capture-get :my/calendar-time))
           (date (if (functionp org-journal-date-format)
                     (funcall org-journal-date-format time)
                   (format-time-string org-journal-date-format time))))
      (insert org-journal-date-prefix date "\n\n")))
  (goto-char (point-max)))

(defun my/calendar-entry-at-point ()
  "Return a portable appointment at point, if one is present."
  (when (and (get-text-property (point) 'cfw:org-file)
             (get-text-property (point) 'cfw:org-h-beg))
    (buffer-substring (point) (1+ (point)))))

(defun my/calendar-entries-on-day (date)
  "Return appointments for DATE, including events spanning multiple days."
  (let* ((data (gethash my/calendar-visible-key my/calendar-cache))
         (entries (copy-sequence (cdr (assoc date data)))))
    (dolist (period (cdr (assq 'periods data)))
      (when (calfw-date-between (nth 0 period) (nth 1 period) date)
        (push (nth 2 period) entries)))
    (seq-filter (lambda (text)
                  (and (stringp text) (get-text-property 0 'cfw:org-file text)
                       (get-text-property 0 'cfw:org-h-beg text)))
                entries)))

(defun my/calendar-edit-event (&optional event)
  "Edit the appointment at point or choose one from the selected day."
  (interactive (list last-input-event))
  (when (mouse-event-p event) (mouse-set-point event))
  (let* ((date (or (get-text-property (point) 'cfw:date) my/calendar-selected-date))
         (entry (my/calendar-entry-at-point)))
    (unless entry
      (let ((entries (and date (my/calendar-entries-on-day date))))
        (unless entries
          (user-error "An diesem Tag gibt es keinen Termin; c legt einen neuen an"))
        (setq entry
              (if (null (cdr entries)) (car entries)
                (let* ((choices (cl-loop for text in entries for n from 1
                                         collect (cons (format "%d. %s" n
                                                               (substring-no-properties text)) text)))
                       (choice (completing-read "Termin bearbeiten: " choices nil t)))
                  (cdr (assoc choice choices)))))))
    (let ((file (get-text-property 0 'cfw:org-file entry))
          (position (get-text-property 0 'cfw:org-h-beg entry)))
      (unless (file-exists-p file)
        (user-error "Die Quelldatei fehlt; bitte den Kalender mit g aktualisieren"))
      (find-file file)
      (when (bound-and-true-p view-mode) (view-mode -1))
      (when (and buffer-read-only (file-writable-p file)) (read-only-mode -1))
      (widen)
      (goto-char (min position (point-max)))
      (org-back-to-heading t)
      (org-show-context 'agenda)
      (org-show-entry))))

(setq calfw-toolbar-buttons
      '((("Heute" . calfw-navi-goto-today-command)
         ("Neuer Termin" . my/calendar-new-event))
        . (("Tag" . (:view day))
           ("Woche" . (:view week))
           ("Monat" . (:view month)))))

(defvar my/calendar-map
  (make-sparse-keymap)
  "Extra commands in the month view; Org entries retain RET/click to edit.")
(define-key my/calendar-map (kbd "c") #'my/calendar-new-event)
(define-key my/calendar-map (kbd "g") #'my/calendar-refresh)
(define-key my/calendar-map (kbd "SPC") #'calfw-org-open-agenda-day)
(define-key my/calendar-map (kbd "RET") #'my/calendar-edit-event)
(define-key my/calendar-map (kbd "<return>") #'my/calendar-edit-event)
;; Persisted event text still contains Calfw's original command bindings.
(define-key my/calendar-map [remap calfw-org-onclick] #'my/calendar-edit-event)

(defun my/calendar-setup ()
  "Set up the header both on first use and after reloading the configuration."
  (setq-local header-line-format
              '(:eval (concat "  c: Neuer Termin · RET: Termin am gewählten Tag bearbeiten · g: aktualisieren"
                              my/calendar-status)))
  (setq-local line-spacing 0.1)
  (when (bound-and-true-p display-line-numbers-mode)
    (display-line-numbers-mode -1)))

;;;###autoload
(defun my/calendar ()
  "Show appointments from `org-agenda-files' in a month grid.
Click an appointment or press RET on it to edit its Org source.
Use c or the Neuer Termin button to create an appointment."
  (interactive)
  (let ((calfw-calendar-mode-hook
         (cons #'my/calendar-setup calfw-calendar-mode-hook)))
    (calfw-open-calendar-buffer
     :contents-sources
     (list (make-calfw-source
            :name "Termine" :data #'my/calendar-data
            :color (if (eq (frame-parameter nil 'background-mode) 'dark)
                       "#74bee9" "#4078a0")))
     :sorter #'calfw-org--schedule-sorter
     :view 'month :custom-map my/calendar-map))
  (my/calendar-setup)
  (my/calendar-remember-date)
  (add-hook 'post-command-hook #'my/calendar-remember-date nil t))

(unless noninteractive
  (add-hook 'after-save-hook #'my/calendar-note-save)
  (unless (timerp my/calendar-preload-timer)
    (setq my/calendar-preload-timer
          (run-at-time 60 60 #'my/calendar-preload))))

(provide 'my-calendar)
;;; calendar.el ends here
