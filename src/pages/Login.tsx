import React, { useState } from 'react'
import { useNavigate } from 'react-router-dom'
import { useApp } from '../data/store'
import { Icon } from '../components/icons'
import { Field } from '../components/ui'

export default function Login() {
  const { t, lang, db, login, mode, signIn, signUp } = useApp()
  const nav = useNavigate()
  const personas = [
    { id: 'u-shopper', icon: 'bag', title: t('login.shopper'), desc: t('login.shopperDesc'), to: '/shop' },
    { id: 'u-merchant', icon: 'store', title: t('login.merchant'), desc: t('login.merchantDesc'), to: '/dashboard' },
    { id: 'u-admin', icon: 'shield', title: t('login.admin'), desc: t('login.adminDesc'), to: '/admin' },
  ]
  const ar = lang === 'ar'
  const [creating, setCreating] = useState(false)
  const [form, setForm] = useState({ email: '', password: '', name: '', phone: '' })
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const set = (k: keyof typeof form) => (e: React.ChangeEvent<HTMLInputElement>) => setForm({ ...form, [k]: e.target.value })

  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    setError('')
    setBusy(true)
    try {
      if (creating) await signUp(form.email, form.password, form.name, form.phone)
      else await signIn(form.email, form.password)
      nav('/')
    } catch (err) {
      setError((err as Error).message)
    } finally {
      setBusy(false)
    }
  }

  if (mode === 'supabase') {
    return (
      <div className="container container--narrow">
        <div className="login-wrap">
          <form onSubmit={submit} style={{ width: '100%', maxWidth: 440 }}>
            <div className="text-center mb-24">
              <span className="eyebrow">{creating ? (ar ? 'حساب جديد' : 'New account') : t('login.title')}</span>
              <h1 className="h1 mt-8">{creating ? (ar ? 'افتح حساب على حانوت' : 'Create your Hanut account') : t('login.title')}</h1>
              <p className="muted small mt-8">{ar ? 'بريدك وكلمة السر بيحموا دكانك وطلباتك.' : 'Your email and password protect your shop and your orders.'}</p>
            </div>
            <div className="card card--pad stack" style={{ gap: 14 }}>
              {creating && (
                <>
                  <Field label={ar ? 'الاسم' : 'Name'}><input className="input" value={form.name} onChange={set('name')} required /></Field>
                  <Field label={ar ? 'الموبايل' : 'Phone'}><input className="input" value={form.phone} onChange={set('phone')} inputMode="tel" /></Field>
                </>
              )}
              <Field label={ar ? 'البريد الإلكتروني' : 'Email'}><input className="input" type="email" value={form.email} onChange={set('email')} required dir="ltr" /></Field>
              <Field label={ar ? 'كلمة السر' : 'Password'}><input className="input" type="password" value={form.password} onChange={set('password')} required dir="ltr" minLength={6} /></Field>
              {error && <div className="notice" style={{ background: 'var(--red-50)', borderColor: '#ecd2cb', color: 'var(--red)' }}>{error}</div>}
              <button className="btn btn--primary btn--block" type="submit" disabled={busy}>
                {busy ? (ar ? 'لحظة…' : 'One moment…') : creating ? (ar ? 'افتح الحساب' : 'Create account') : (ar ? 'دخول' : 'Sign in')}
              </button>
              <button className="btn btn--quiet btn--block" type="button" onClick={() => { setCreating(!creating); setError('') }}>
                {creating ? (ar ? 'عندي حساب بالفعل' : 'I already have an account') : (ar ? 'ماعنديش حساب — افتح واحد' : 'No account — create one')}
              </button>
            </div>
          </form>
        </div>
      </div>
    )
  }

  return (
    <div className="container container--narrow">
      <div className="login-wrap">
        <div style={{ width: '100%' }}>
          <div className="text-center mb-24">
            <span className="eyebrow">{t('login.title')}</span>
            <h1 className="h1 mt-8">{t('login.title')}</h1>
            <p className="muted small mt-8" style={{ maxWidth: 460, marginInline: 'auto' }}>{t('login.sub')}</p>
          </div>
          <div className="grid grid-3">
            {personas.map(p => {
              const user = db.users.find(u => u.id === p.id)!
              return (
                <button key={p.id} className="persona" onClick={() => { login(p.id); nav(p.to) }}>
                  <span className="persona__ico"><Icon name={p.icon} size={20} /></span>
                  <div>
                    <div style={{ fontWeight: 600 }}>{p.title}</div>
                    <div className="tiny muted">{user.nameAr} · {user.phone}</div>
                  </div>
                  <p className="tiny muted">{p.desc}</p>
                  <span className="btn btn--ghost btn--sm" style={{ alignSelf: 'flex-start' }}>{t('login.enter')}<Icon name="arrow" size={13} /></span>
                </button>
              )
            })}
          </div>
          <div className="text-center mt-24">
            <button className="btn btn--quiet" onClick={() => nav('/shop')}>{t('login.guest')}</button>
          </div>
        </div>
      </div>
    </div>
  )
}
