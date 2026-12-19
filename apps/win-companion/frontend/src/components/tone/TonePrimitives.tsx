import {
  useEffect,
  useId,
  useRef,
  type ButtonHTMLAttributes,
  type InputHTMLAttributes,
  type ReactNode,
} from 'react';
import { Switch as BaseSwitch } from '@base-ui/react/switch';
import { AnimatePresence, motion } from 'motion/react';
import { X } from 'lucide-react';

export type ToneButtonVariant = 'primary' | 'secondary' | 'ghost' | 'destructive' | 'link' | 'accent';
export type ToneButtonSize = 'xs' | 'sm' | 'md' | 'lg' | 'icon' | 'icon-sm';

export interface ToneButtonProps extends ButtonHTMLAttributes<HTMLButtonElement> {
  variant?: ToneButtonVariant;
  size?: ToneButtonSize;
  loading?: boolean;
}

export function ToneButton({
  variant = 'primary',
  size = 'md',
  loading = false,
  className = '',
  children,
  type = 'button',
  disabled,
  ...rest
}: ToneButtonProps) {
  return (
    <button
      type={type}
      disabled={disabled || loading}
      data-variant={variant}
      data-size={size}
      data-loading={loading ? 'true' : undefined}
      className={`tone-btn tone-focus sd-pressable ${className}`.trim()}
      {...rest}
    >
      <span className="tone-btn-label inline-flex items-center gap-2">{children}</span>
    </button>
  );
}

export type ToneBadgeTone = 'neutral' | 'success' | 'warning' | 'destructive' | 'accent';

export function ToneBadge({
  tone = 'neutral',
  icon,
  size = 'sm',
  className = '',
  children,
}: {
  tone?: ToneBadgeTone;
  icon?: ReactNode;
  size?: 'sm' | 'md';
  className?: string;
  children: ReactNode;
}) {
  const toneAttr = tone === 'destructive' ? 'destructive' : tone;
  return (
    <span className={`tone-badge ${className}`.trim()} data-size={size} data-tone={toneAttr}>
      {icon && (
        <span className="tone-badge-icon" aria-hidden="true">
          {icon}
        </span>
      )}
      <span>{children}</span>
    </span>
  );
}

export function ToneSwitch({
  checked,
  onCheckedChange,
  label,
  disabled = false,
  tone = 'primary',
}: {
  checked: boolean;
  onCheckedChange: (next: boolean) => void;
  label: string;
  disabled?: boolean;
  tone?: 'primary' | 'accent';
}) {
  return (
    <BaseSwitch.Root
      checked={checked}
      onCheckedChange={onCheckedChange}
      disabled={disabled}
      aria-label={label}
      data-tone={tone}
      className="tone-switch tone-focus shrink-0"
    >
      <BaseSwitch.Thumb
        render={(props) => (
          <motion.span
            {...(props as Record<string, unknown>)}
            layout
            transition={{ type: 'spring', stiffness: 520, damping: 32, mass: 0.8 }}
            className="tone-switch-thumb"
          />
        )}
      />
    </BaseSwitch.Root>
  );
}

export interface ToneSegmentedOption<T extends string> {
  value: T;
  label: string;
}

export function ToneSegmented<T extends string>({
  value,
  options,
  onChange,
  ariaLabel,
  className = '',
  fullWidth = false,
}: {
  value: T;
  options: readonly ToneSegmentedOption<T>[];
  onChange: (next: T) => void;
  ariaLabel: string;
  className?: string;
  fullWidth?: boolean;
}) {
  const groupId = useId();

  return (
    <div
      role="group"
      aria-label={ariaLabel}
      className={`tone-segmented relative ${
        fullWidth
          ? 'w-full rounded-[var(--tone-radius-md)] bg-[var(--tone-bg-subtle)] p-1'
          : 'rounded-[var(--tone-radius-pill)] bg-[var(--tone-bg-subtle)] p-0.5'
      } ${className}`.trim()}
    >
      {options.map((opt) => {
        const active = opt.value === value;
        return (
          <button
            key={opt.value}
            type="button"
            aria-pressed={active}
            data-active={active ? 'true' : 'false'}
            onClick={() => onChange(opt.value)}
            className={`tone-segmented-item relative z-10 ${fullWidth ? 'flex-1 rounded-[var(--tone-radius-sm)]' : ''}`.trim()}
            style={{ backgroundColor: 'transparent', borderColor: 'transparent', boxShadow: 'none' }}
          >
            {active && (
              <motion.span
                layoutId={`seg-${groupId}`}
                transition={{ type: 'spring', stiffness: 500, damping: 36 }}
                aria-hidden="true"
                className={`absolute inset-0 -z-10 border border-[var(--tone-border-strong)] bg-[var(--tone-bg-surface)] shadow-[var(--tone-shadow-xs)] ${
                  fullWidth ? 'rounded-[var(--tone-radius-sm)]' : 'rounded-[var(--tone-radius-pill)]'
                }`}
              />
            )}
            <span className="relative z-10">{opt.label}</span>
          </button>
        );
      })}
    </div>
  );
}

export function ToneCheckbox({
  checked,
  onCheckedChange,
  disabled = false,
  className = '',
  children,
}: {
  checked: boolean;
  onCheckedChange: (checked: boolean) => void;
  disabled?: boolean;
  className?: string;
  children?: ReactNode;
}) {
  return (
    <label className={`tone-checkbox select-none ${disabled ? 'cursor-not-allowed opacity-50' : ''} ${className}`.trim()}>
      <input
        type="checkbox"
        checked={checked}
        disabled={disabled}
        onChange={(event) => onCheckedChange(event.target.checked)}
        className="sr-only"
      />
      <span aria-hidden="true" data-checked={checked ? 'true' : 'false'} className="tone-checkbox-box">
        <svg
          viewBox="0 0 12 12"
          width="11"
          height="11"
          fill="none"
          stroke="currentColor"
          strokeWidth="2"
          strokeLinecap="round"
          strokeLinejoin="round"
        >
          <path
            d="M2.5 6.2 5 8.7 9.5 3.4"
            pathLength={1}
            className="tone-checkbox-path"
            data-checked={checked ? 'true' : 'false'}
          />
        </svg>
      </span>
      {children}
    </label>
  );
}

export function ToneInput({
  className = '',
  invalid = false,
  ...rest
}: InputHTMLAttributes<HTMLInputElement> & { invalid?: boolean }) {
  return (
    <input
      aria-invalid={invalid || undefined}
      data-invalid={invalid ? 'true' : undefined}
      className={`tone-input tone-focus ${className}`.trim()}
      {...rest}
    />
  );
}

export function ToneDialog({
  open,
  onClose,
  title,
  closeLabel = 'Close',
  children,
  footer,
  maxWidth = '26rem',
}: {
  open: boolean;
  onClose: () => void;
  title: string;
  closeLabel?: string;
  children: ReactNode;
  footer?: ReactNode;
  maxWidth?: string;
}) {
  const titleId = useId();
  const contentRef = useRef<HTMLDivElement>(null);
  const closeRef = useRef(onClose);
  closeRef.current = onClose;
  const previousFocusRef = useRef<HTMLElement | null>(null);

  useEffect(() => {
    if (!open) return;
    previousFocusRef.current = document.activeElement instanceof HTMLElement ? document.activeElement : null;
    const focusTimer = window.requestAnimationFrame(() => {
      const target =
        contentRef.current?.querySelector<HTMLElement>(
          'input:not([disabled]), button:not([data-dialog-close]):not([disabled])',
        ) ?? contentRef.current;
      target?.focus();
    });
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.isComposing) return;
      if (event.key === 'Tab' && contentRef.current) {
        const items = contentRef.current.querySelectorAll<HTMLElement>(
          'button:enabled, input:enabled, select:enabled, textarea:enabled, a[href], [tabindex="0"]',
        );
        const first = items[0];
        const last = items[items.length - 1];
        if (!items.length || !contentRef.current.contains(document.activeElement) ||
            document.activeElement === contentRef.current || document.activeElement === (event.shiftKey ? first : last)) {
          event.preventDefault();
          (event.shiftKey ? last : first)?.focus();
        }
      }
      if (event.key === 'Escape') {
        event.stopPropagation();
        closeRef.current();
      }
    };
    window.addEventListener('keydown', onKeyDown, true);
    return () => {
      window.cancelAnimationFrame(focusTimer);
      window.removeEventListener('keydown', onKeyDown, true);
      previousFocusRef.current?.focus();
    };
  }, [open]);

  return (
    <AnimatePresence>
      {open && (
        <>
          <motion.div
            key="backdrop"
            initial={{ opacity: 0 }}
            animate={{ opacity: 1 }}
            exit={{ opacity: 0 }}
            transition={{ duration: 0.14, ease: [0.23, 1, 0.32, 1] }}
            className="tone-dialog-backdrop"
            onClick={onClose}
            aria-hidden="true"
          />
          <motion.div
            key="dialog"
            ref={contentRef}
            role="dialog"
            aria-modal="true"
            aria-labelledby={titleId}
            tabIndex={-1}
            initial={{ opacity: 0, scale: 0.97, y: 4 }}
            animate={{ opacity: 1, scale: 1, y: 0 }}
            exit={{ opacity: 0, scale: 0.985, y: 2 }}
            transition={{ duration: 0.2, ease: [0.16, 1, 0.3, 1] }}
            className="tone-dialog-content"
            style={{ width: `min(calc(100vw - 2rem), ${maxWidth})` }}
          >
            <div className="tone-dialog-header">
              <h3 id={titleId} className="tone-dialog-title">
                {title}
              </h3>
              <button
                type="button"
                data-dialog-close
                aria-label={closeLabel}
                onClick={onClose}
                className="tone-overlay-close tone-focus"
              >
                <X size={16} aria-hidden="true" />
              </button>
            </div>
            <div className="tone-dialog-body space-y-3">{children}</div>
            {footer && <div className="tone-dialog-footer">{footer}</div>}
          </motion.div>
        </>
      )}
    </AnimatePresence>
  );
}
