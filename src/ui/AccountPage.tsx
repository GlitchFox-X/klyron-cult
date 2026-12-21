import { useEffect, useRef, useState } from 'react';
import type { FormEvent } from 'react';
import type { Session } from '@supabase/supabase-js';
import { ArrowRight, LogOut, Plus, Trash2 } from 'lucide-react';
import { supabase } from './supabase';

type Address = {
  id: string;
  full_name: string;
  phone: string;
  address1: string;
  address2?: string;
  city: string;
  state: string;
  pincode: string;
  is_default: boolean;
};

const EMAIL_COOLDOWN_MS = 60_000;
const cooldownKey = (email: string) => `klyron-auth-email-cooldown:${email.trim().toLowerCase()}`;

function authMessage(error: unknown, action: 'signup' | 'resend' | 'recovery' | 'signin' | 'google' | 'password') {
  const value = error as { message?: string; code?: string; status?: number };
  const raw = value?.message || '';
  const lowered = `${raw} ${value?.code || ''}`.toLowerCase();
  if (lowered.includes('email rate limit') || lowered.includes('over_email_send_rate_limit') || lowered.includes('over_request_rate_limit') || value?.status === 429) {
    return 'Supabase has temporarily limited email requests. Wait at least a minute before trying again. If this continues, check the Auth email rate limits and SMTP settings in your Supabase Dashboard.';
  }
  if (action === 'signin' && lowered.includes('email not confirmed')) {
    return 'This account still needs email confirmation. Use the resend confirmation option below, or sign in after confirming your email.';
  }
  if (action === 'google') return raw || 'Google sign-in could not start. Please try again.';
  if (action === 'recovery') return raw || 'The password reset email could not be requested. Please try again later.';
  if (action === 'resend') return raw || 'The confirmation email could not be requested. Please try again later.';
  if (action === 'signup') return raw || 'Account creation could not be completed. Please try again.';
  if (action === 'password') return raw || 'The password could not be updated. Please try again.';
  return raw || 'Sign-in failed. Check your email and password, then try again.';
}

export default function AccountPage() {
  const [session, setSession] = useState<Session | null>(null);
  const [signup, setSignup] = useState(false);
  const [resetMode, setResetMode] = useState(false);
  const [confirmationPending, setConfirmationPending] = useState(false);
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [newPassword, setNewPassword] = useState('');
  const [name, setName] = useState('');
  const [message, setMessage] = useState('');
  const [orders, setOrders] = useState<any[]>([]);
  const [addresses, setAddresses] = useState<Address[]>([]);
  const [addressForm, setAddressForm] = useState({ phone: '', address1: '', address2: '', city: '', state: '', pincode: '' });
  const [busy, setBusy] = useState(false);
  const [cooldownSeconds, setCooldownSeconds] = useState(0);
  const emailActionInFlight = useRef(false);

  useEffect(() => {
    const client = supabase;
    if (!client) return;
    let active = true;
    void client.auth.getSession().then(({ data }) => {
      if (active) setSession(data.session);
    }).catch(() => {
      if (active) setMessage('Your account session could not be checked. Refresh the page and try again.');
    });
    const { data: { subscription } } = client.auth.onAuthStateChange((event, next) => {
      setSession(next);
      if (event === 'PASSWORD_RECOVERY') setResetMode(true);
    });
    return () => {
      active = false;
      subscription.unsubscribe();
    };
  }, []);

  useEffect(() => {
    const updateCooldown = () => {
      if (!email.trim()) {
        setCooldownSeconds(0);
        return;
      }
      try {
        const until = Number(localStorage.getItem(cooldownKey(email)) || 0);
        const remaining = Math.max(0, Math.ceil((until - Date.now()) / 1000));
        setCooldownSeconds(remaining);
        if (until && remaining === 0) localStorage.removeItem(cooldownKey(email));
      } catch {
        setCooldownSeconds(0);
      }
    };
    updateCooldown();
    const timer = window.setInterval(updateCooldown, 1000);
    return () => window.clearInterval(timer);
  }, [email]);

  useEffect(() => {
    const client = supabase;
    if (!session || !client) return;
    let active = true;
    void Promise.all([
      client.from('profiles').select('full_name').eq('id', session.user.id).maybeSingle(),
      client.from('addresses').select('*').order('is_default', { ascending: false }),
      client.from('orders').select('id,created_at,total_paise,payment_status,admin_status,fulfilment_status,tracking_number,tracking_url,order_items(product_name,size,quantity)').order('created_at', { ascending: false }),
    ]).then(([profile, addressResult, orderResult]) => {
      if (!active) return;
      if (profile.data?.full_name) setName(profile.data.full_name);
      if (addressResult.error || orderResult.error) setMessage('Some account information is unavailable. Check your Supabase configuration and RLS policies.');
      setAddresses(addressResult.data || []);
      setOrders(orderResult.data || []);
    }).catch(() => {
      if (active) setMessage('Some account information is unavailable. Refresh the page and try again.');
    });
    return () => { active = false; };
  }, [session]);

  function startEmailCooldown(targetEmail: string) {
    const until = Date.now() + EMAIL_COOLDOWN_MS;
    try { localStorage.setItem(cooldownKey(targetEmail), String(until)); } catch { /* cooldown still applies in component state */ }
    if (targetEmail.trim().toLowerCase() === email.trim().toLowerCase()) setCooldownSeconds(Math.ceil(EMAIL_COOLDOWN_MS / 1000));
  }

  async function submit(event: FormEvent) {
    event.preventDefault();
    const client = supabase;
    if (!client) {
      setMessage('Add VITE_SUPABASE_URL and VITE_SUPABASE_ANON_KEY to enable accounts.');
      return;
    }
    if (signup && cooldownSeconds > 0) {
      setMessage(`Please wait ${cooldownSeconds} seconds before requesting another email.`);
      return;
    }
    if (signup && emailActionInFlight.current) return;

    if (signup) emailActionInFlight.current = true;
    setBusy(true);
    setMessage('');
    try {
      if (resetMode) {
        const { error } = await client.auth.updateUser({ password: newPassword });
        if (error) throw error;
        setResetMode(false);
        setNewPassword('');
        setMessage('Password updated. You can now sign in.');
      } else if (signup) {
        const result = await client.auth.signUp({ email: email.trim(), password, options: { data: { full_name: name } } });
        if (result.error) throw result.error;
        if (!result.data.session) {
          startEmailCooldown(email);
          setConfirmationPending(true);
          setSignup(false);
          setMessage('If this email needs confirmation, check your inbox and spam folder. You can sign in after confirming, or request one resend below.');
        } else {
          startEmailCooldown(email);
          setMessage('Account created and signed in.');
        }
      } else {
        const result = await client.auth.signInWithPassword({ email: email.trim(), password });
        if (result.error) throw result.error;
        setConfirmationPending(false);
      }
    } catch (error) {
      const detail = authMessage(error, resetMode ? 'password' : signup ? 'signup' : 'signin');
      if (signup && detail.startsWith('Supabase has temporarily limited')) startEmailCooldown(email);
      if (detail.includes('still needs email confirmation')) setConfirmationPending(true);
      setMessage(detail);
    } finally {
      if (signup) emailActionInFlight.current = false;
      setBusy(false);
    }
  }

  async function resendConfirmation() {
    const client = supabase;
    if (!client) return;
    if (!email.trim()) {
      setMessage('Enter the email address for the account first.');
      return;
    }
    if (cooldownSeconds > 0) {
      setMessage(`Please wait ${cooldownSeconds} seconds before requesting another email.`);
      return;
    }
    if (emailActionInFlight.current) return;
    emailActionInFlight.current = true;
    setBusy(true);
    setMessage('');
    try {
      const { error } = await client.auth.resend({ type: 'signup', email: email.trim() });
      if (error) throw error;
      startEmailCooldown(email);
      setConfirmationPending(true);
      setMessage('If this account needs confirmation, a new email has been requested. Check your inbox and spam folder.');
    } catch (error) {
      const detail = authMessage(error, 'resend');
      if (detail.startsWith('Supabase has temporarily limited')) startEmailCooldown(email);
      setMessage(detail);
    } finally {
      emailActionInFlight.current = false;
      setBusy(false);
    }
  }

  async function requestPasswordReset() {
    const client = supabase;
    if (!client) return;
    if (!email.trim()) {
      setMessage('Enter your email address first.');
      return;
    }
    if (cooldownSeconds > 0) {
      setMessage(`Please wait ${cooldownSeconds} seconds before requesting another email.`);
      return;
    }
    if (emailActionInFlight.current) return;
    emailActionInFlight.current = true;
    setBusy(true);
    setMessage('');
    try {
      const { error } = await client.auth.resetPasswordForEmail(email.trim(), { redirectTo: `${location.origin}/#/account` });
      if (error) throw error;
      startEmailCooldown(email);
      setMessage('If an account uses this address, a password reset email has been requested.');
    } catch (error) {
      const detail = authMessage(error, 'recovery');
      if (detail.startsWith('Supabase has temporarily limited')) startEmailCooldown(email);
      setMessage(detail);
    } finally {
      emailActionInFlight.current = false;
      setBusy(false);
    }
  }

  async function signInWithGoogle() {
    if (!supabase) return;
    setBusy(true);
    setMessage('');
    try {
      const { error } = await supabase.auth.signInWithOAuth({ provider: 'google', options: { redirectTo: `${location.origin}/auth/callback` } });
      if (error) throw error;
    } catch (error) {
      setMessage(authMessage(error, 'google'));
      setBusy(false);
    }
  }

  async function saveName(event: FormEvent) {
    event.preventDefault();
    if (!supabase || !session) return;
    const { error } = await supabase.from('profiles').update({ full_name: name, updated_at: new Date().toISOString() }).eq('id', session.user.id);
    setMessage(error?.message || 'Profile saved.');
  }

  async function addAddress(event: FormEvent) {
    event.preventDefault();
    if (!supabase || !session) return;
    setBusy(true);
    const { error } = await supabase.from('addresses').insert({
      user_id: session.user.id,
      full_name: name || session.user.email,
      phone: addressForm.phone,
      address1: addressForm.address1,
      address2: addressForm.address2,
      city: addressForm.city,
      state: addressForm.state,
      pincode: addressForm.pincode,
      is_default: addresses.length === 0,
    }).select().single();
    if (error) setMessage(error.message);
    else {
      setAddressForm({ phone: '', address1: '', address2: '', city: '', state: '', pincode: '' });
      const { data } = await supabase.from('addresses').select('*').order('is_default', { ascending: false });
      setAddresses(data || []);
      setMessage('Address saved.');
    }
    setBusy(false);
  }

  async function removeAddress(id: string) {
    if (!supabase) return;
    const { error } = await supabase.from('addresses').delete().eq('id', id);
    if (error) setMessage(error.message);
    else setAddresses(items => items.filter(item => item.id !== id));
  }

  if (session && !resetMode) return <section className="info-page wrap account-page">
    <p className="eyebrow">YOUR KLYRØN CULT ACCOUNT</p>
    <h1>YOUR <em>ORDERS.</em></h1>
    <p>Signed in as {session.user.email}</p>
    <button className="button button-outline" onClick={() => void supabase!.auth.signOut()}>SIGN OUT <LogOut size={14}/></button>
    {message && <p role="status">{message}</p>}
    <div className="account-columns">
      <div>
        <h2>PROFILE</h2>
        <form className="account-form" onSubmit={saveName}>
          <input required value={name} placeholder="FULL NAME" onChange={event => setName(event.target.value)}/>
          <button className="button button-outline">SAVE PROFILE</button>
        </form>
        <h2>SAVED ADDRESSES</h2>
        <div className="address-list">{addresses.map(address => <article key={address.id}>
          <div><b>{address.full_name} {address.is_default && <small>DEFAULT</small>}</b><span>{address.address1}{address.address2 ? `, ${address.address2}` : ''}, {address.city}, {address.state} {address.pincode}</span><span>{address.phone}</span></div>
          <button onClick={() => void removeAddress(address.id)} aria-label="Remove address"><Trash2 size={14}/></button>
        </article>)}</div>
        <form className="account-form" onSubmit={addAddress}>
          <input required placeholder="PHONE" value={addressForm.phone} onChange={event => setAddressForm({ ...addressForm, phone: event.target.value })}/>
          <input required placeholder="ADDRESS LINE 1" value={addressForm.address1} onChange={event => setAddressForm({ ...addressForm, address1: event.target.value })}/>
          <input placeholder="ADDRESS LINE 2" value={addressForm.address2} onChange={event => setAddressForm({ ...addressForm, address2: event.target.value })}/>
          <div><input required placeholder="CITY" value={addressForm.city} onChange={event => setAddressForm({ ...addressForm, city: event.target.value })}/><input required placeholder="STATE" value={addressForm.state} onChange={event => setAddressForm({ ...addressForm, state: event.target.value })}/></div>
          <input required placeholder="PIN CODE" value={addressForm.pincode} onChange={event => setAddressForm({ ...addressForm, pincode: event.target.value })}/>
          <button disabled={busy} className="button button-outline">SAVE ADDRESS <Plus size={14}/></button>
        </form>
      </div>
      <div>
        <h2>ORDER HISTORY</h2>
        <div className="orders-list">{orders.length ? orders.map(order => <article key={order.id}>
          <div><b>ORDER {order.id.slice(0, 8).toUpperCase()}</b><span>{new Date(order.created_at).toLocaleDateString('en-IN')} · payment {order.payment_status} · review {order.admin_status} · fulfilment {order.fulfilment_status}</span>{(order.order_items || []).map((item: any) => <span key={item.product_name + item.size}>{item.product_name} / {item.size} × {item.quantity}</span>)}</div>
          <strong>₹{(order.total_paise / 100).toLocaleString('en-IN')}</strong>
          {order.tracking_url && <a href={order.tracking_url}>TRACK PACKAGE ↗</a>}
        </article>) : <p>No orders yet. Your next favorite is waiting.</p>}</div>
      </div>
    </div>
  </section>;

  const emailButtonLabel = busy
    ? 'PLEASE WAIT'
    : resetMode
      ? 'SAVE PASSWORD'
      : signup
        ? cooldownSeconds > 0 ? `WAIT ${cooldownSeconds}s` : 'CREATE ACCOUNT'
        : 'SIGN IN';

  return <section className="info-page wrap">
    <p className="eyebrow">YOUR KLYRØN CULT ACCOUNT</p>
    <h1>{resetMode ? 'RESET YOUR' : 'SIGN IN TO'}<br/><em>{resetMode ? 'PASSWORD.' : signup ? 'JOIN THE UNIVERSE.' : 'YOUR WORLD.'}</em></h1>
    {!supabase && <p role="status">Sign-in is not active yet. Configure Supabase to enable customer accounts.</p>}
    {!resetMode && <><button type="button" disabled={!supabase || busy} className="button button-outline google-sign-in" onClick={() => void signInWithGoogle()}>CONTINUE WITH GOOGLE <ArrowRight size={15}/></button><p className="auth-divider">OR USE EMAIL</p></>}
    <form className="track-form" onSubmit={submit}>
      {resetMode
        ? <input required minLength={8} type="password" placeholder="NEW PASSWORD (8+ CHARACTERS)" value={newPassword} onChange={event => setNewPassword(event.target.value)}/>
        : <>{signup && <input required placeholder="FULL NAME" value={name} onChange={event => setName(event.target.value)}/>}<input required type="email" placeholder="EMAIL ADDRESS" value={email} onChange={event => setEmail(event.target.value)}/><input required minLength={8} type="password" placeholder="PASSWORD (8+ CHARACTERS)" value={password} onChange={event => setPassword(event.target.value)}/></>}
      <button disabled={busy || !supabase || (signup && cooldownSeconds > 0)} className="button button-light">{emailButtonLabel} <ArrowRight size={15}/></button>
      {message && <p role="status">{message}</p>}
    </form>
    {!resetMode && <>
      <button className="auth-switch" onClick={() => { setSignup(!signup); setMessage(''); }}>{signup ? 'Already have an account? Sign in' : 'New here? Create an account'}</button>
      {!signup && confirmationPending && <button className="auth-switch" disabled={busy || cooldownSeconds > 0 || !supabase} onClick={() => void resendConfirmation()}>{cooldownSeconds > 0 ? `Resend confirmation in ${cooldownSeconds}s` : 'Resend confirmation email'}</button>}
      {!signup && supabase && <button className="auth-switch" disabled={busy || cooldownSeconds > 0} onClick={() => void requestPasswordReset()}>{cooldownSeconds > 0 ? `Password reset email available in ${cooldownSeconds}s` : 'Forgot password?'}</button>}
    </>}
  </section>;
}
