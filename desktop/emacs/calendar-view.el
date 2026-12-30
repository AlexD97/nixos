;;; calendar-view.el --- Pixel-aligned calendar view -*- lexical-binding: t; -*-

;; Display layer only.  Reading Org files, caching and creating/editing events
;; is done by my-calendar.el.  Columns are placed at pixel positions, so wide
;; glyphs cannot shift them, and the grid is redrawn whenever its window changes
;; size.

(require 'my-calendar (expand-file-name "my-calendar.el"
                                        (file-name-directory
                                         (or load-file-name buffer-file-name
                                             default-directory))))
(require 'holidays)
(require 'cal-iso)

;; Dynamically scoped parameters of `calendar-holiday-list'.
(defvar displayed-month)
(defvar displayed-year)

;;; Faces

(defgroup my/calendar-view nil "Desktop calendar." :group 'calendar)

(defface my/calendar-view-title '((t :inherit default :height 1.5 :weight bold))
  "Month title.")
(defface my/calendar-view-grid
  '((((background dark)) :background "#3b4048") (t :background "#dcdde0"))
  "Vertical grid lines (background colour).")
(defface my/calendar-view-row
  '((((background dark)) :overline "#3b4048") (t :overline "#dcdde0"))
  "Horizontal grid lines (overline colour).")
(defface my/calendar-view-dim
  '((((background dark)) :foreground "#7f848e") (t :foreground "#8a8c93"))
  "Secondary text such as week numbers.")
(defface my/calendar-view-weekend
  '((((background dark)) :background "#2c3038") (t :background "#f1f2f4"))
  "Background of Saturdays, Sundays and public holidays.")
(defface my/calendar-view-selected
  '((((background dark)) :background "#2f3d55") (t :background "#e1eafc"))
  "Background of the selected day.")
(defface my/calendar-view-today
  '((((background dark)) :background "#61afef" :foreground "#21252b" :weight bold)
    (t :background "#4078f2" :foreground "#ffffff" :weight bold))
  "Number of the current day.")
(defface my/calendar-view-holiday
  '((((background dark)) :foreground "#e06c75") (t :foreground "#c9372c"))
  "Public holidays.")
(defface my/calendar-view-time
  '((((background dark)) :foreground "#61afef") (t :foreground "#2f62d0"))
  "Start time of an event.")
(defface my/calendar-view-todo
  '((((background dark)) :foreground "#d19a66") (t :foreground "#a35a00"))
  "Open tasks.")
(defface my/calendar-view-done
  '((t :inherit my/calendar-view-dim :strike-through t))
  "Finished tasks.")
(defface my/calendar-view-allday
  '((((background dark)) :background "#2f4a3a" :foreground "#b5dba0")
    (t :background "#d9efd8" :foreground "#245c26"))
  "All-day events.")
(defface my/calendar-view-span
  '((((background dark)) :background "#46375a" :foreground "#dcb8ee")
    (t :background "#e8dcf5" :foreground "#5f2a86"))
  "Events spanning several days.")
(defface my/calendar-view-button
  '((((background dark)) :background "#353b45") (t :background "#e8e9ec"))
  "Toolbar buttons.")

;;; State

(defvar-local my/calendar-view-date nil "Selected day.")
(defvar-local my/calendar-view-kind 'month "One of `month', `week' and `day'.")
(defvar-local my/calendar-view--overlay nil)
(defvar-local my/calendar-view--rendering nil)
(defvar-local my/calendar-view--drawn nil
  "Everything the current text depends on, to skip needless redrawing.")

;;; Text measurement

(defun my/calendar-view--width (string)
  "Return the pixel width of STRING, measuring only when necessary."
  (if (string-match-p "\\`[ -~ -ÿ]*\\'" string)
      (* (length string) (default-font-width))
    (string-pixel-width string (current-buffer))))

(defun my/calendar-view--split (string pixels)
  "Return how many characters of STRING fit into PIXELS."
  (if (<= (my/calendar-view--width string) pixels) (length string)
    (let ((low 0) (high (length string)))
      (while (< (1+ low) high)
        (let ((middle (/ (+ low high) 2)))
          (if (<= (my/calendar-view--width (substring string 0 middle)) pixels)
              (setq low middle)
            (setq high middle))))
      low)))

(defun my/calendar-view--fit (string pixels)
  "Shorten STRING to PIXELS, marking the cut with an ellipsis."
  (if (<= (my/calendar-view--width string) pixels) string
    (let ((room (- pixels (my/calendar-view--width "…"))))
      (if (< room 0) ""
        (concat (string-trim-right
                 (substring string 0 (my/calendar-view--split string room)))
                (propertize "…" 'face (get-text-property 0 'face string)))))))

(defun my/calendar-view--wrap (string pixels)
  "Break STRING into lines of at most PIXELS, preferably between words."
  (let (lines)
    (while (> (length string) 0)
      (let* ((fit (max 1 (my/calendar-view--split string pixels)))
             (space (and (< fit (length string))
                         (cl-position ?\s string :end (1+ fit) :from-end t)))
             (cut (if (and space (> space 0)) space fit)))
        (push (substring string 0 cut) lines)
        (setq string (string-trim-left (substring string cut)))))
    (or (nreverse lines) (list ""))))

;;; Events

(defun my/calendar-view--done-keywords ()
  "Return the Org keywords which mark finished entries."
  (cl-loop for sequence in (default-value 'org-todo-keywords)
           for words = (mapcar (lambda (word) (car (split-string word "(")))
                               (cdr sequence))
           append (if (member "|" words) (cdr (member "|" words)) (last words))))

(defun my/calendar-view--todo-keywords ()
  "Return all Org keywords."
  (cl-loop for sequence in (default-value 'org-todo-keywords)
           append (delete "|" (mapcar (lambda (word) (car (split-string word "(")))
                                      (cdr sequence)))))

(defun my/calendar-view--parse (text &optional begin end)
  "Turn the cached event TEXT, lasting from BEGIN to END, into a plist."
  (let* ((case-fold-search nil)
         (title (substring-no-properties text))
         (time (and (get-text-property 0 'time-of-day text)
                    (string-match "\\`\\([0-9]\\{2\\}:[0-9]\\{2\\}\\) +" title)
                    (match-string 1 title)))
         (title (if time (substring title (match-end 0)) title))
         (keyword (and (string-match "\\`\\([^ ]+\\) +" title)
                       (car (member (match-string 1 title)
                                    (my/calendar-view--todo-keywords)))))
         (title (if keyword (substring title (match-end 0)) title))
         (state (cond ((null keyword) nil)
                      ((member keyword (my/calendar-view--done-keywords)) 'done)
                      (t 'todo))))
    (list :title title :time time :state state :begin begin :end end
          :file (get-text-property 0 'cfw:org-file text)
          :position (get-text-property 0 'cfw:org-h-beg text))))

(defun my/calendar-view--label (event)
  "Return the marker and title of EVENT."
  (concat (pcase (plist-get event :state) ('done "✓\u00a0") ('todo "○\u00a0"))
          (plist-get event :title)))

(defun my/calendar-view--face (event)
  "Return the face for the title of EVENT."
  (cond ((eq (plist-get event :state) 'done) 'my/calendar-view-done)
        ((plist-get event :begin) 'my/calendar-view-span)
        ((eq (plist-get event :state) 'todo) 'my/calendar-view-todo)
        ((plist-get event :time) nil)
        (t 'my/calendar-view-allday)))

(defvar my/calendar-view-event-map
  (let ((map (make-sparse-keymap)))
    (define-key map [mouse-1] #'my/calendar-view-edit)
    map)
  "Keymap on events.")

(defun my/calendar-view--event-properties (event)
  "Return text properties linking to the Org source of EVENT."
  (list 'cfw:org-file (plist-get event :file)
        'cfw:org-h-beg (plist-get event :position)
        'my/event event
        'mouse-face 'highlight
        'keymap my/calendar-view-event-map
        'help-echo (concat (when (plist-get event :time)
                             (concat (plist-get event :time) "  "))
                           (my/calendar-view--label event))))

(defun my/calendar-view--data ()
  "Return cached events around the selected day and refresh them if stale."
  (let* ((range (my/calendar-month-range my/calendar-view-date 0))
         (key (my/calendar-key (car range) (cdr range)))
         (data (gethash key my/calendar-cache :missing)))
    (when (eq data :missing)
      (setq data (my/calendar-month-load key))
      (unless (eq data :missing) (puthash key data my/calendar-cache)))
    (setq my/calendar-visible-key key)
    (when (my/calendar-needs-refresh-p key)
      (setq my/calendar-status
            (if (eq data :missing) "  ·  Termine werden geladen …" ""))
      (my/calendar-request-data key t)
      (my/calendar-preload my/calendar-view-date))
    (unless (eq data :missing) data)))

(defun my/calendar-view--holidays ()
  "Return a hash table from absolute days to holiday names."
  (let ((table (make-hash-table))
        (displayed-month (calendar-extract-month my/calendar-view-date))
        (displayed-year (calendar-extract-year my/calendar-view-date)))
    (dolist (entry (calendar-holiday-list) table)
      (push (cadr entry)
            (gethash (calendar-absolute-from-gregorian (car entry)) table)))))

;;; Arranging events in one row of days

(defun my/calendar-view--item-lines (event width maximum)
  "Return EVENT as a list of (EVENT . STRING) lines for a cell of WIDTH pixels.
In the month view, use at most MAXIMUM lines."
  (let ((time (plist-get event :time))
        (label (propertize (my/calendar-view--label event)
                           'face (my/calendar-view--face event))))
    (pcase my/calendar-view-kind
      ('month
       (let* ((prefix (if time (concat time " ") ""))
              (room (- width (my/calendar-view--width prefix)))
              ;; In narrow columns, the title starts below the time.
              (below (and time (> maximum 1) (< room (* 11 (default-font-width)))))
              (room (if below width room))
              (lines (if (= maximum 1) (list label)
                       (my/calendar-view--wrap label room))))
         (when (> (length lines) maximum)
           (setq lines (append (seq-take lines (1- maximum))
                               (list (string-join (seq-drop lines (1- maximum))
                                                  " ")))))
         (when below
           (setq lines (cons "" lines)))
         (cl-loop for line in lines for first = t then nil
                  collect
                  (cons event
                        (concat (propertize
                                 (cond (first prefix) (below "")
                                       (t (make-string (length prefix) ?\s)))
                                 'face (if (eq (plist-get event :state) 'done)
                                           'my/calendar-view-dim
                                         'my/calendar-view-time))
                                (my/calendar-view--fit line room))))))
      (_
       (append (when time
                 (list (cons event (propertize time 'face 'my/calendar-view-time))))
               (mapcar (lambda (line) (cons event line))
                       (my/calendar-view--wrap label width))
               (list nil))))))

(defun my/calendar-view--arrange (first columns height width days spans)
  "Lay out a row of COLUMNS days from absolute day FIRST in HEIGHT lines.
WIDTH is the usable pixel width of a cell.  DAYS maps absolute days to events
and SPANS lists multi-day events.  Return a vector of columns, each a vector of
lines: nil, (EVENT . STRING), (span . EVENT) or (more . COUNT)."
  (let ((lanes (make-vector columns nil))
        (result (make-vector columns nil)))
    ;; Multi-day events first, each on the same line on all of its days.
    (dolist (span spans)
      (let ((from (max 0 (- (plist-get span :begin) first)))
            (to (min (1- columns) (- (plist-get span :end) first))))
        (when (<= from to)
          (let ((lane 0))
            (while (cl-loop for column from from to to
                            thereis (assq lane (aref lanes column)))
              (cl-incf lane))
            (cl-loop for column from from to to
                     do (push (cons lane span) (aref lanes column)))))))
    (dotimes (column columns result)
      (let* ((used (aref lanes column))
             (lines (make-vector height nil))
             (hidden 0)
             (items (gethash (+ first column) days))
             (next 0)
             (free (lambda ()
                     (while (assq next used) (cl-incf next))
                     next))
             ;; Every event takes at least one line.  Reserve the last one for
             ;; the counter if they cannot all be shown.
             (span-lines (if used (1+ (apply #'max (mapcar #'car used))) 0))
             blocks needed
             ;; Titles wrap to up to three lines while the day has room.
             (_ (cl-loop for maximum from 3 downto 1
                         do (setq blocks
                                  (mapcar (lambda (event)
                                            (my/calendar-view--item-lines
                                             event width maximum))
                                          items)
                                  needed
                                  (max span-lines
                                       (+ (if (= maximum 1) (length used) span-lines)
                                          (cl-loop for block in blocks
                                                   sum (length (remq nil block))))))
                         until (<= needed height)))
             (limit (if (> needed height) (1- height) height)))
        (dolist (entry used)
          (if (< (car entry) limit)
              (aset lines (car entry) (cons 'span (cdr entry)))
            (cl-incf hidden)))
        ;; Wrapped titles stay together below the bars; single lines fill gaps.
        (when (or (not (eq my/calendar-view-kind 'month))
                  (seq-some #'cdr blocks))
          (setq next span-lines))
        (dolist (block blocks)
          (if (or (> hidden 0)
                  (> (+ (funcall free) (length (remq nil block))) limit))
              (cl-incf hidden)
            (dolist (line block)
              (funcall free)
              (when (< next limit) (aset lines next line))
              (cl-incf next))))
        (when (> hidden 0)
          (aset lines (1- height) (cons 'more hidden)))
        (aset result column lines)))))

;;; Drawing

(defun my/calendar-view--space (kind pixels &optional face)
  "Insert a stretch.  KIND is :width or :align-to, measured in PIXELS."
  (insert (propertize " " 'display (list 'space kind (list pixels)) 'face face)))

(defun my/calendar-view--button (label command &optional face)
  "Return a clickable LABEL running COMMAND."
  (let ((map (make-sparse-keymap)))
    (define-key map [mouse-1] command)
    (propertize (concat " " label " ")
                'face (or face 'my/calendar-view-button) 'mouse-face 'highlight
                'keymap map 'pointer 'hand)))

(defun my/calendar-view--title ()
  "Return the heading for the current view."
  (let* ((date my/calendar-view-date)
         (month (calendar-month-name (calendar-extract-month date)))
         (year (calendar-extract-year date))
         (iso (calendar-iso-from-absolute (calendar-absolute-from-gregorian date))))
    (pcase my/calendar-view-kind
      ('month (format "%s %d" month year))
      ('week (format "KW %d · %s %d" (car iso) month year))
      ('day (format "%s, %d. %s %d" (calendar-day-name date)
                    (calendar-extract-day date) month year)))))

(defun my/calendar-view--insert-toolbar (width margin)
  "Insert title and buttons for a window of WIDTH pixels with MARGIN."
  (let* ((title (propertize (my/calendar-view--title) 'face 'my/calendar-view-title))
         (buttons
          (concat
           (my/calendar-view--button "‹" #'my/calendar-view-previous) " "
           (my/calendar-view--button "Heute" #'my/calendar-view-today) " "
           (my/calendar-view--button "›" #'my/calendar-view-next) "   "
           (mapconcat (lambda (entry)
                        (my/calendar-view--button
                         (nth 1 entry) (nth 2 entry)
                         (when (eq (car entry) my/calendar-view-kind)
                           'my/calendar-view-today)))
                      '((month "Monat" my/calendar-view-month)
                        (week "Woche" my/calendar-view-week)
                        (day "Tag" my/calendar-view-day)))
           "   "
           (my/calendar-view--button "+ Termin" #'my/calendar-view-new)))
         (button-width (string-pixel-width buttons (current-buffer)))
         (title-width (string-pixel-width title (current-buffer))))
    (my/calendar-view--space :align-to margin)
    (insert title)
    (if (> (+ title-width button-width (* 3 margin)) width)
        (progn (insert "\n") (my/calendar-view--space :align-to margin))
      (my/calendar-view--space :align-to (- width margin button-width)))
    (insert buttons "\n")
    (insert (propertize "\n" 'line-height t 'face '(:height 0.4)))))

(defun my/calendar-view--insert-line (edges day-face draw &optional row-face height)
  "Insert one grid line.
EDGES are the pixel positions of the columns.  DAY-FACE returns the background
face of a column, and DRAW inserts its content and returns the number of columns
used.  ROW-FACE covers the whole line, HEIGHT is its pixel height."
  (let ((start (point)) (columns (1- (length edges))) (column 0))
    (while (< column columns)
      (my/calendar-view--space :align-to (aref edges column))
      (let* ((from (point))
             (face (funcall day-face column))
             (used (funcall draw column)))
        (my/calendar-view--space :align-to (aref edges (+ column used)))
        (when face (add-face-text-property from (point) face t))
        ;; Empty space belongs to the day as well, so that it can be clicked.
        (when-let* ((date (get-text-property from 'cfw:date)))
          (put-text-property from (point) 'cfw:date date))
        (cl-incf column used)))
    (when row-face (add-face-text-property start (point) row-face t))
    (insert (propertize "\n" 'line-height (or height t)))))

(defun my/calendar-view--draw (data height reserve)
  "Draw DATA for a window HEIGHT pixels high, leaving RESERVE free."
  (let* ((width (window-body-width nil t))
         (unit (default-font-width))
         (line (default-line-height))
         (today (calendar-absolute-from-gregorian (calendar-current-date)))
         (selected (calendar-absolute-from-gregorian my/calendar-view-date))
         (month (calendar-extract-month my/calendar-view-date))
         (range (my/calendar-month-range my/calendar-view-date 0))
         (monthp (eq my/calendar-view-kind 'month))
         (columns (if (eq my/calendar-view-kind 'day) 1 7))
         (first (pcase my/calendar-view-kind
                  ('month (calendar-absolute-from-gregorian (car range)))
                  ('week (- selected (mod (1- selected) 7)))
                  ('day selected)))
         (rows (if monthp
                   (/ (- (calendar-absolute-from-gregorian (cdr range)) first -1) 7)
                 1))
         (left (* 4 unit))
         (right (- width unit))
         (edges (vconcat (cl-loop for column from 0 to columns
                                  collect (+ left (/ (* column (- right left))
                                                     columns)))))
         (pad (max 2 (/ unit 2)))
         (inner (- (aref edges 1) (aref edges 0) 1 (* 2 pad)))
         (days (make-hash-table))
         (holidays (my/calendar-view--holidays))
         spans)
    (dolist (row data)
      (if (eq (car row) 'periods)
          (dolist (period (cdr row))
            (push (my/calendar-view--parse
                   (nth 2 period)
                   (calendar-absolute-from-gregorian (nth 0 period))
                   (calendar-absolute-from-gregorian (nth 1 period)))
                  spans))
        (puthash (calendar-absolute-from-gregorian (car row))
                 (mapcar #'my/calendar-view--parse
                         ;; All-day events directly follow the multi-day ones.
                         (let ((sorted (sort (copy-sequence (cdr row))
                                             #'calfw-org--schedule-sorter)))
                           (append
                            (seq-remove (lambda (text)
                                          (get-text-property 0 'time-of-day text))
                                        sorted)
                            (seq-filter (lambda (text)
                                          (get-text-property 0 'time-of-day text))
                                        sorted))))
                 days)))
    (setq spans (sort spans (lambda (a b)
                              (let ((x (plist-get a :begin)) (y (plist-get b :begin)))
                                (if (= x y) (> (plist-get a :end) (plist-get b :end))
                                  (< x y))))))
    (my/calendar-view--insert-toolbar width unit)
    ;; Weekday names, abbreviated if necessary.
    (unless (= columns 1)
      (let ((short (> (* 12 unit) inner)))
        (when monthp
          (my/calendar-view--space :align-to unit)
          (insert (propertize "KW" 'face 'my/calendar-view-dim)))
        (my/calendar-view--insert-line
         edges #'ignore
         (lambda (column)
           (let ((name (aref calendar-day-name-array (mod (1+ column) 7))))
             (my/calendar-view--space :width (1+ pad))
             (insert (propertize (if short (substring name 0 2) name)
                                 'face '(:inherit my/calendar-view-dim :weight bold))))
           1))))
    (let* ((used (cdr (window-text-pixel-size nil (point-min) (point))))
           (row-height (max (* 2 line) (/ (- height used reserve) rows)))
           (lines (max 2 (/ row-height line)))
           (line-pixels (/ row-height lines))
           ;; One line also takes what is left over by rounding.
           (rest-pixels (+ line-pixels (mod row-height lines))))
      (dotimes (row rows)
        (let* ((start (+ first (* row 7)))
               (layout (my/calendar-view--arrange start columns (1- lines)
                                                  inner days spans))
               (background
                (lambda (column)
                  (let ((day (+ start column)))
                    (cond ((and (= day selected) (> columns 1))
                           'my/calendar-view-selected)
                          ((and (> columns 1)
                                (or (memq (mod day 7) '(0 6))
                                    (seq-some #'my/calendar-public-holiday-p
                                              (gethash day holidays))))
                           'my/calendar-view-weekend)))))
               (outside
                (lambda (day)
                  (and monthp (/= month (calendar-extract-month
                                         (calendar-gregorian-from-absolute day)))))))
          ;; Day numbers and holidays.
          (let ((line-start (point)))
            (my/calendar-view--space :align-to unit)
            (when monthp
              (insert (propertize (format "%2d" (car (calendar-iso-from-absolute start)))
                                  'face 'my/calendar-view-dim)))
            (my/calendar-view--insert-line
             edges background
             (lambda (column)
               (let* ((day (+ start column))
                      (date (calendar-gregorian-from-absolute day))
                      (names (gethash day holidays))
                      (free (seq-some #'my/calendar-public-holiday-p names))
                      (number (format (if (= columns 1) " %d. " " %d ")
                                      (calendar-extract-day date)))
                      (from (point)))
                 (my/calendar-view--space :width 1 'my/calendar-view-grid)
                 (insert (propertize
                          number 'my/day-start t 'face
                          (cond ((= day today) 'my/calendar-view-today)
                                ((funcall outside day) 'my/calendar-view-dim)
                                (free '(:inherit my/calendar-view-holiday :weight bold))
                                (t 'bold))))
                 (when names
                   (let* ((text (string-join (reverse names) " · "))
                          (room (- inner (* unit (1+ (length number)))))
                          (shown (my/calendar-view--fit text room)))
                     ;; A few letters and an ellipsis would only be noise.
                     (when (and (not (equal shown text)) (< room (* 7 unit)))
                       (setq shown ""))
                     (insert (propertize
                              (concat " " shown)
                              'help-echo text
                              'face (if (and free (not (funcall outside day)))
                                        'my/calendar-view-holiday
                                      'my/calendar-view-dim)))))
                 (put-text-property from (point) 'cfw:date date))
               1)
             nil (if monthp rest-pixels line-pixels))
            (add-face-text-property line-start (point) 'my/calendar-view-row t))
          ;; Events.
          (dotimes (index (1- lines))
            (my/calendar-view--insert-line
             edges background
             (lambda (column)
               (let* ((day (+ start column))
                      (date (calendar-gregorian-from-absolute day))
                      (cell (aref (aref layout column) index))
                      (from (point)) (used 1))
                 (my/calendar-view--space :width 1 'my/calendar-view-grid)
                 (pcase cell
                   ('nil (my/calendar-view--space :width pad))
                   (`(more . ,count)
                    (my/calendar-view--space :width pad)
                    (insert (propertize
                             (my/calendar-view--fit
                              (if (= count 1) "+1 weiterer"
                                (format "+%d weitere" count))
                              inner)
                             'face '(:inherit my/calendar-view-dim :weight bold)
                             'mouse-face 'highlight
                             'help-echo "Tag anzeigen"
                             'keymap (let ((map (make-sparse-keymap)))
                                       (define-key map [mouse-1]
                                                   #'my/calendar-view-day-at-mouse)
                                       map))))
                   (`(span . ,event)
                    (while (and (< (+ column used) columns)
                                (eq event (cdr-safe
                                           (aref (aref layout (+ column used)) index))))
                      (cl-incf used))
                    (let ((begin (point))
                          (end (aref edges (+ column used)))
                          (face (list :inherit (my/calendar-view--face event)
                                      :background
                                      (face-background 'my/calendar-view-span nil t))))
                      (my/calendar-view--space :width pad face)
                      (insert (propertize
                               (my/calendar-view--fit
                                (concat (when (< (plist-get event :begin) day) "← ")
                                        (my/calendar-view--label event))
                                (- end (aref edges column) 1 (* 2 pad)))
                               'face face))
                      (my/calendar-view--space :align-to (- end 2) face)
                      (add-text-properties
                       begin (point) (my/calendar-view--event-properties event))))
                   (`(,event . ,text)
                    (let* ((begin (point))
                           (face (my/calendar-view--face event))
                           (chip (eq face 'my/calendar-view-allday)))
                      (my/calendar-view--space :width pad (and chip face))
                      (insert text)
                      (when chip
                        (my/calendar-view--space
                         :align-to (- (aref edges (1+ column)) 2) face))
                      (add-text-properties
                       begin (point) (my/calendar-view--event-properties event)))))
                 (put-text-property from (point) 'cfw:date date)
                 used))
             nil (if (and (not monthp) (= index (- lines 2)))
                     rest-pixels line-pixels))))))
    (delete-char -1)))

(defvar my/calendar-view--gc nil
  "Original `gc-cons-threshold' while garbage collection is postponed.")

(defun my/calendar-view--postpone-gc ()
  "Collect garbage when Emacs is idle rather than while drawing."
  (unless my/calendar-view--gc
    (setq my/calendar-view--gc gc-cons-threshold
          gc-cons-threshold (max gc-cons-threshold (* 64 1024 1024)))
    (run-with-idle-timer 1 nil
                         (lambda ()
                           (setq gc-cons-threshold my/calendar-view--gc
                                 my/calendar-view--gc nil)))))

(defun my/calendar-view-render (&optional window)
  "Redraw the calendar for WINDOW, keeping the selected day."
  (let ((window (or window (get-buffer-window (current-buffer) t))))
    ;; Never touch the text of any other buffer.
    (when (and (window-live-p window)
               (eq (buffer-local-value 'major-mode (window-buffer window))
                   'my/calendar-view-mode)
               (not (buffer-local-value 'my/calendar-view--rendering
                                        (window-buffer window))))
      (my/calendar-view--postpone-gc)
      (save-selected-window
        (select-window window t)
        (let* ((my/calendar-view--rendering t)
               (inhibit-read-only t)
               (inhibit-modification-hooks t)
               (height (window-body-height nil t))
               (event (get-text-property (point) 'my/event))
               (data (my/calendar-view--data))
               (state (list (window-body-width nil t) height
                            (default-font-width) (default-line-height)
                            (calendar-current-date) my/calendar-view-date
                            my/calendar-view-kind custom-enabled-themes)))
          ;; Opening a window triggers several hooks; draw only once.
          (unless (and (eq data (car my/calendar-view--drawn))
                       (equal state (cdr my/calendar-view--drawn)))
            ;; Fallback fonts (emoji, CJK) make some lines higher than planned.
            ;; Draw again with less space if the last line is cut off.
            (cl-loop with reserve = 0
                     repeat 4
                     do (erase-buffer)
                     (my/calendar-view--draw data height reserve)
                     (set-window-start nil (point-min) t)
                     for visible = (pos-visible-in-window-p (1- (point-max)) nil t)
                     until (= (length visible) 2)
                     do (cl-incf reserve (if visible (max 1 (nth 3 visible))
                                           (default-line-height))))
            (setq my/calendar-view--drawn (cons data state)))
          (setq my/calendar-selected-date my/calendar-view-date)
          (set-window-start nil (point-min) t)
          (set-window-hscroll nil 0)
          (my/calendar-view--goto-selected event)
          (set-buffer-modified-p nil)
          (force-mode-line-update))))))

(defun my/calendar-view--goto-selected (&optional event)
  "Move point to EVENT on the selected day, or else to its day number."
  (goto-char (point-min))
  (let ((found nil))
    (when event
      (while (and (not found) (not (eobp)))
        (if (and (equal (get-text-property (point) 'my/event) event)
                 (equal (get-text-property (point) 'cfw:date) my/calendar-view-date))
            (setq found (point))
          (goto-char (next-single-property-change (point) 'my/event nil (point-max))))))
    (unless found
      (goto-char (point-min))
      (while (and (not (eobp))
                  (not (and (get-text-property (point) 'my/day-start)
                            (equal (get-text-property (point) 'cfw:date)
                                   my/calendar-view-date))))
        (goto-char (next-property-change (point) nil (point-max)))))
    (my/calendar-view--highlight)))

(defun my/calendar-view--highlight ()
  "Highlight the event at point and show its full title."
  (let ((event (get-text-property (point) 'my/event)))
    (unless my/calendar-view--overlay
      (setq my/calendar-view--overlay (make-overlay (point) (point)))
      (overlay-put my/calendar-view--overlay 'face 'my/calendar-view-today))
    (if (not event) (delete-overlay my/calendar-view--overlay)
      (move-overlay my/calendar-view--overlay
                    (previous-single-property-change (1+ (point)) 'my/event
                                                     nil (point-min))
                    (next-single-property-change (point) 'my/event nil (point-max))))))

(defun my/calendar-view--redraw-all (&rest _)
  "Redraw every visible calendar after its data changed."
  (dolist (buffer (buffer-list))
    (when (eq (buffer-local-value 'major-mode buffer) 'my/calendar-view-mode)
      (with-current-buffer buffer (my/calendar-view-render)))))

;;; Commands

(defun my/calendar-view--select (absolute)
  "Select the day with number ABSOLUTE."
  (setq my/calendar-view-date (calendar-gregorian-from-absolute absolute))
  (deactivate-mark)
  (goto-char (point-min))
  (my/calendar-view-render))

(defun my/calendar-view--move (days)
  "Move the selection by DAYS."
  (my/calendar-view--select
   (+ days (calendar-absolute-from-gregorian my/calendar-view-date))))

(defun my/calendar-view-forward-day (count)
  "Select the day COUNT days later."
  (interactive "p") (my/calendar-view--move count))
(defun my/calendar-view-backward-day (count)
  "Select the day COUNT days earlier."
  (interactive "p") (my/calendar-view--move (- count)))
(defun my/calendar-view-forward-week (count)
  "Select the day COUNT weeks later."
  (interactive "p") (my/calendar-view--move (* 7 count)))
(defun my/calendar-view-backward-week (count)
  "Select the day COUNT weeks earlier."
  (interactive "p") (my/calendar-view--move (* -7 count)))

(defun my/calendar-view-next (&optional count)
  "Show the next month, week or day, COUNT times."
  (interactive "p")
  (setq count (or count 1))
  (pcase my/calendar-view-kind
    ('day (my/calendar-view--move count))
    ('week (my/calendar-view--move (* 7 count)))
    ('month
     (let ((month (calendar-extract-month my/calendar-view-date))
           (year (calendar-extract-year my/calendar-view-date)))
       (calendar-increment-month month year count)
       (my/calendar-view--select
        (calendar-absolute-from-gregorian
         (list month
               (min (calendar-extract-day my/calendar-view-date)
                    (calendar-last-day-of-month month year))
               year)))))))

(defun my/calendar-view-previous (&optional count)
  "Show the previous month, week or day, COUNT times."
  (interactive "p") (my/calendar-view-next (- (or count 1))))

(defun my/calendar-view-today ()
  "Select the current day."
  (interactive)
  (my/calendar-view--select
   (calendar-absolute-from-gregorian (calendar-current-date))))

(defun my/calendar-view-goto (date)
  "Select DATE, read like any Org date."
  (interactive (list (org-read-date nil t nil "Gehe zu: ")))
  (my/calendar-view--select (time-to-days date)))

(defun my/calendar-view--switch (kind)
  "Change the view to KIND."
  (setq my/calendar-view-kind kind)
  (my/calendar-view-render))

(defun my/calendar-view-month () "Show a month." (interactive)
       (my/calendar-view--switch 'month))
(defun my/calendar-view-week () "Show a week." (interactive)
       (my/calendar-view--switch 'week))
(defun my/calendar-view-day () "Show a day." (interactive)
       (my/calendar-view--switch 'day))

(defun my/calendar-view--date-at-mouse (event)
  "Return the day at mouse EVENT, including later days of a multi-day bar."
  (let* ((position (event-start event))
         (point (posn-point position))
         (date (and (integerp point) (get-text-property point 'cfw:date))))
    (when date
      (let* ((x (car (posn-x-y position)))
             (width (window-body-width nil t))
             (unit (default-font-width))
             (left (* 4 unit))
             (column (min 6 (max 0 (/ (* 7 (- x left)) (max 1 (- width unit left))))))
             (absolute (calendar-absolute-from-gregorian date)))
        (if (eq my/calendar-view-kind 'day) date
          (calendar-gregorian-from-absolute
           (+ (- absolute (mod (1- absolute) 7)) column)))))))

(defun my/calendar-view-click (event)
  "Select the day at mouse EVENT."
  (interactive "e")
  (select-window (posn-window (event-start event)))
  (when-let* ((date (my/calendar-view--date-at-mouse event)))
    (my/calendar-view--select (calendar-absolute-from-gregorian date))))

(defun my/calendar-view-day-at-mouse (event)
  "Show all events of the day at mouse EVENT."
  (interactive "e")
  (my/calendar-view-click event)
  (my/calendar-view-day))

(defun my/calendar-view-next-event (count)
  "Move to the next event, or COUNT events on."
  (interactive "p")
  (let ((direction (if (< count 0) -1 1)) (origin (point)) target)
    (save-excursion
      (let ((starts nil) (current (get-text-property (point) 'my/event)))
        (goto-char (point-min))
        (while (not (eobp))
          (when-let* ((event (get-text-property (point) 'my/event)))
            (unless (or (eq event current)
                        (rassq event starts))
              (push (cons (point) event) starts)))
          (goto-char (next-single-property-change (point) 'my/event nil (point-max))))
        ;; Order by day, then by line.
        (setq starts
              (sort (mapcar #'car starts)
                    (lambda (a b)
                      (my/calendar-view--before-p a b))))
        (setq target
              (if (> direction 0)
                  (seq-find (lambda (p) (my/calendar-view--before-p origin p)) starts)
                (seq-find (lambda (p) (my/calendar-view--before-p p origin))
                          (reverse starts))))))
    (unless target (user-error "Keine weiteren Termine in dieser Ansicht"))
    (let ((date (get-text-property target 'cfw:date))
          (event (get-text-property target 'my/event)))
      (goto-char target)
      (setq my/calendar-view-date date)
      (my/calendar-view-render)
      ;; Selecting a day of an adjacent month changes the grid.
      (my/calendar-view--goto-selected event)
      (message "%s" (get-text-property (point) 'help-echo)))))

(defun my/calendar-view--before-p (a b)
  "Return non-nil if buffer position A precedes B, comparing the days first."
  (let ((x (get-text-property a 'cfw:date)) (y (get-text-property b 'cfw:date)))
    (if (or (null x) (null y) (equal x y)) (< a b)
      (< (calendar-absolute-from-gregorian x) (calendar-absolute-from-gregorian y)))))

(defun my/calendar-view-previous-event (count)
  "Move to the previous event, or COUNT events back."
  (interactive "p") (my/calendar-view-next-event (- count)))

(defun my/calendar-view--sync ()
  "Point the commands of my-calendar.el at this calendar."
  (let ((range (my/calendar-month-range my/calendar-view-date 0)))
    (setq my/calendar-selected-date my/calendar-view-date
          my/calendar-visible-key (my/calendar-key (car range) (cdr range)))))

(defun my/calendar-view-edit (&optional event)
  "Open the Org source of the event at point or at mouse EVENT.
On a day number, choose among the events of that day."
  (interactive (list last-input-event))
  (when (mouse-event-p event) (mouse-set-point event))
  (my/calendar-view--sync)
  (my/calendar-edit-event nil))

(defun my/calendar-view-new ()
  "Create an event on the selected day."
  (interactive)
  (my/calendar-view--sync)
  (my/calendar-view--goto-selected)
  (my/calendar-new-event))

(defun my/calendar-view-refresh ()
  "Read changed Org files again."
  (interactive)
  (my/calendar-refresh))

(defun my/calendar-view-quit ()
  "Close the calendar, including the frame opened for it by Waybar."
  (interactive)
  (if (and (frame-parameter nil 'my-calendar) (one-window-p t))
      (delete-frame)
    (quit-window)))

(defvar my/calendar-view-mode-map
  (let ((map (make-sparse-keymap)))
    (suppress-keymap map)
    (pcase-dolist
        (`(,command . ,keys)
         '((my/calendar-view-forward-day "<right>" "C-f" "l")
           (my/calendar-view-backward-day "<left>" "C-b" "h")
           (my/calendar-view-forward-week "<down>" "C-n" "j")
           (my/calendar-view-backward-week "<up>" "C-p" "k")
           (my/calendar-view-next "n" ">" "<next>" "C-v")
           (my/calendar-view-previous "p" "<" "<prior>" "M-v")
           (my/calendar-view-today "t" "." "<home>")
           (my/calendar-view-goto "G")
           (my/calendar-view-month "m" "M")
           (my/calendar-view-week "w" "W")
           (my/calendar-view-day "d" "D" "SPC")
           (my/calendar-view-next-event "TAB" "<tab>")
           (my/calendar-view-previous-event "<backtab>" "S-<tab>")
           (my/calendar-view-edit "RET" "<return>")
           (my/calendar-view-new "c" "+")
           (my/calendar-view-refresh "g")
           (my/calendar-view-quit "q")
           (my/calendar-view-click "<mouse-1>")
           ;; The grid always fills its window, so there is nothing to scroll.
           (ignore "<down-mouse-1>" "<drag-mouse-1>" "<double-mouse-1>"
                   "<triple-mouse-1>"
                   "<wheel-up>" "<wheel-down>" "<wheel-left>" "<wheel-right>")))
      (dolist (key keys) (define-key map (kbd key) command)))
    map)
  "Keymap of the calendar.")

(define-derived-mode my/calendar-view-mode special-mode "Kalender"
  "Calendar showing appointments from `org-agenda-files'."
  (setq-local truncate-lines t
              line-spacing nil
              cursor-type nil
              cursor-in-non-selected-windows nil
              left-fringe-width 0
              right-fringe-width 0
              left-margin-width 0
              right-margin-width 0
              vertical-scroll-bar nil
              auto-hscroll-mode nil
              scroll-margin 0
              nobreak-char-display nil ; used after the task markers
              ;; Their minor-mode keymaps would override the wheel bindings.
              ultra-scroll-mode nil
              pixel-scroll-precision-mode nil
              header-line-format nil
              mode-line-format
              '(:eval (concat " c neu · RET öffnen · TAB nächster · m/w/d Ansicht"
                              " · n/p blättern · t heute · q schließen"
                              my/calendar-status)))
  (buffer-disable-undo)
  (setq my/calendar-view-date (calendar-current-date))
  (add-hook 'window-size-change-functions #'my/calendar-view-render nil t)
  (add-hook 'window-buffer-change-functions #'my/calendar-view-render nil t)
  (add-hook 'text-scale-mode-hook #'my/calendar-view-render nil t))

(defun my/calendar-view--buffer ()
  "Return a calendar buffer which no other window is showing.
Windows of different sizes cannot share one buffer, as its text is laid out for
the exact size of its window."
  (or (seq-find (lambda (buffer)
                  (and (eq (buffer-local-value 'major-mode buffer)
                           'my/calendar-view-mode)
                       (null (remq (selected-window)
                                   (get-buffer-window-list buffer nil t)))))
                (buffer-list))
      (with-current-buffer (generate-new-buffer "*Kalender*")
        (my/calendar-view-mode)
        (current-buffer))))

;;;###autoload
(defun my/calendar-view ()
  "Show the calendar for the current day."
  (interactive)
  (my/calendar-view--postpone-gc)
  (switch-to-buffer (my/calendar-view--buffer))
  (setq my/calendar-view-date (calendar-current-date))
  ;; A new frame has not got its final size yet; the window hooks draw it.
  (unless (frame-parameter nil 'my-calendar)
    (my/calendar-view-render)))

(add-hook 'my/calendar-redraw-hook #'my/calendar-view--redraw-all)

(provide 'my-calendar-view)
;;; calendar-view.el ends here
