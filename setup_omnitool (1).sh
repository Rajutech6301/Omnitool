#!/usr/bin/env bash
# OmniTool one-shot setup. Run in a GitHub Codespace terminal:
#   bash setup_omnitool.sh https://your-service.onrender.com
set -e

BACKEND_URL="${1:-}"
if [ -z "$BACKEND_URL" ]; then
  read -p "Your Render backend address (https://....onrender.com): " BACKEND_URL
fi
BACKEND_URL="${BACKEND_URL%/}"
DIR="$HOME/omnitool-app"
if [ -e "$DIR" ]; then echo "$DIR already exists. Remove it first:  rm -rf $DIR"; exit 1; fi
cd "$HOME"

if [ -z "$OMNI_DRY" ]; then
  echo "==> Creating Expo project (this takes a few minutes)..."
  npx --yes create-expo-app@latest omnitool-app --template blank-typescript --yes
else
  mkdir -p omnitool-app
fi
cd omnitool-app
rm -f App.tsx index.ts

if [ -z "$OMNI_DRY" ]; then
  echo "==> Installing libraries with matching versions..."
  npm pkg set main=expo-router/entry
  npx expo install expo-router expo-linking expo-constants expo-status-bar react-native-safe-area-context react-native-screens expo-document-picker expo-image-picker expo-file-system expo-sharing expo-secure-store @expo/vector-icons
  npm install @tanstack/react-query
fi

echo "==> Writing app files..."
cat > "app.json" << '__OMNI_EOF__'
{
  "expo": {
    "name": "OmniTool",
    "slug": "omnitool",
    "version": "1.0.0",
    "orientation": "portrait",
    "scheme": "omnitool",
    "userInterfaceStyle": "light",
    "android": { "package": "com.omnitool.app" },
    "ios": { "bundleIdentifier": "com.omnitool.app", "supportsTablet": true },
    "plugins": ["expo-router", "expo-secure-store"]
  }
}
__OMNI_EOF__
mkdir -p "app/(tabs)"
cat > "app/(tabs)/_layout.tsx" << '__OMNI_EOF__'
import { Redirect, Tabs } from "expo-router";
import React from "react";
import { ActivityIndicator, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { useAuth } from "@/src/auth";
import { colors } from "@/src/theme";
import { Icon } from "@/src/ui";

const tab = (title: string, icon: string) => ({
  title,
  tabBarIcon: ({ focused, color }: { focused: boolean; color: string }) => <Icon name={focused ? icon : `${icon}-outline`} size={24} color={color} />,
});

export default function TabsLayout() {
  const { user, loading } = useAuth();
  const insets = useSafeAreaInsets();
  if (loading) return <View style={{ flex: 1, justifyContent: "center" }}><ActivityIndicator color={colors.brandPrimary} /></View>;
  if (!user) return <Redirect href="/" />;
  return (
    <Tabs screenOptions={{
      headerShown: false, tabBarActiveTintColor: colors.onBrandPrimary, tabBarInactiveTintColor: colors.muted,
      tabBarStyle: { backgroundColor: "rgba(255,255,255,0.96)", borderTopColor: colors.border, height: 62 + insets.bottom, paddingBottom: insets.bottom + 6, paddingTop: 8 },
      tabBarLabelStyle: { fontWeight: "800", fontSize: 12 },
    }}>
      <Tabs.Screen name="tools" options={tab("Tools", "grid")} />
      <Tabs.Screen name="notes" options={tab("Notes", "document-text")} />
      <Tabs.Screen name="expenses" options={tab("Expenses", "wallet")} />
      <Tabs.Screen name="profile" options={tab("Profile", "person")} />
    </Tabs>
  );
}
__OMNI_EOF__
mkdir -p "app/(tabs)"
cat > "app/(tabs)/expenses.tsx" << '__OMNI_EOF__'
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useRouter } from "expo-router";
import React from "react";
import { Alert, Pressable, ScrollView, Text, View } from "react-native";

import { Expense, api } from "@/src/api";
import { useAuth } from "@/src/auth";
import { IMAGES, catOf, fmt } from "@/src/constants";
import { colors, radius, spacing } from "@/src/theme";
import { Empty, ErrorView, Header, IconBox, PillButton, Skeleton, shadow } from "@/src/ui";

const dateLabel = (d: string) => {
  try { return new Date(d + "T00:00:00").toLocaleDateString("en-IN", { day: "numeric", month: "short", year: "numeric" }); } catch { return d; }
};

export default function Expenses() {
  const { user } = useAuth();
  const cur = user?.currency ?? "INR";
  const router = useRouter();
  const qc = useQueryClient();
  const { data, isLoading, error, refetch } = useQuery({ queryKey: ["expenses"], queryFn: () => api<Expense[]>("/expenses") });
  const del = useMutation({ mutationFn: (id: string) => api(`/expenses/${id}`, "DELETE"), onSuccess: () => qc.invalidateQueries({ queryKey: ["expenses"] }) });

  const items = data ?? [];
  const total = items.reduce((s, e) => s + e.amount, 0);
  const byCat: Record<string, number> = {};
  items.forEach((e) => (byCat[e.category] = (byCat[e.category] ?? 0) + e.amount));
  const groups: Record<string, Expense[]> = {};
  items.forEach((e) => (groups[e.date] = [...(groups[e.date] ?? []), e]));

  return (
    <View style={{ flex: 1, backgroundColor: colors.surface }}>
      <Header title="Expenses" subtitle="Every rupee, accounted for" />
      <ScrollView contentContainerStyle={{ padding: spacing.xl, paddingBottom: 130, gap: spacing.lg }}>
        {isLoading ? <Skeleton h={120} n={3} /> : error ? <ErrorView onRetry={refetch} /> : items.length === 0 ? <Empty image={IMAGES.expensesEmpty} text="No expenses logged yet. Let's start tracking." /> : (<>
          <View style={[{ backgroundColor: colors.surfaceSecondary, borderRadius: radius.lg, padding: spacing.xl, gap: spacing.md }, shadow]}>
            <Text style={{ color: colors.muted, fontWeight: "700" }}>Total spent</Text>
            <Text style={{ fontSize: 36, fontWeight: "800", color: colors.onSurface }} adjustsFontSizeToFit numberOfLines={1}>{fmt(total, cur)}</Text>
            <View style={{ flexDirection: "row", height: 14, borderRadius: 7, overflow: "hidden", backgroundColor: colors.surfaceTertiary }}>
              {Object.entries(byCat).map(([k, v]) => <View key={k} style={{ flex: v, backgroundColor: catOf(k).color }} />)}
            </View>
            <View style={{ flexDirection: "row", flexWrap: "wrap", gap: spacing.md }}>
              {Object.entries(byCat).sort((a, b) => b[1] - a[1]).map(([k, v]) => (
                <View key={k} style={{ flexDirection: "row", alignItems: "center", gap: 6 }}>
                  <View style={{ width: 10, height: 10, borderRadius: 5, backgroundColor: catOf(k).color }} />
                  <Text style={{ fontSize: 13, color: colors.onSurfaceSecondary }}>{k} · {fmt(v, cur)}</Text>
                </View>
              ))}
            </View>
          </View>
          {Object.keys(groups).sort().reverse().map((d) => (
            <View key={d} style={{ gap: spacing.sm }}>
              <Text style={{ fontWeight: "800", color: colors.muted, marginTop: spacing.sm }}>{dateLabel(d)}</Text>
              {groups[d].map((e) => (
                <Pressable key={e.id} onLongPress={() => Alert.alert("Delete this entry?", e.title, [{ text: "Cancel" }, { text: "Delete", style: "destructive", onPress: () => del.mutate(e.id) }])}
                  style={[{ flexDirection: "row", alignItems: "center", gap: spacing.md, backgroundColor: colors.surfaceSecondary, borderRadius: radius.lg, padding: spacing.md }, shadow]}>
                  <IconBox name={catOf(e.category).icon} bg={catOf(e.category).color} color={colors.onSurface} size={46} />
                  <View style={{ flex: 1 }}>
                    <Text style={{ fontSize: 16, fontWeight: "700", color: colors.onSurface }} numberOfLines={1}>{e.title}</Text>
                    <Text style={{ fontSize: 12, color: colors.muted }}>{e.category}{e.kind === "bill" ? " · Bill" : ""}</Text>
                  </View>
                  <Text style={{ fontSize: 16, fontWeight: "800", color: colors.onSurface }}>{fmt(e.amount, cur)}</Text>
                </Pressable>
              ))}
            </View>
          ))}
          <Text style={{ textAlign: "center", color: colors.muted, fontSize: 12 }}>Long-press an entry to delete it</Text>
        </>)}
      </ScrollView>
      <View style={{ position: "absolute", left: spacing.xl, right: spacing.xl, bottom: spacing.lg }}>
        <PillButton label="Add Expense" icon="add-circle" onPress={() => router.push("/expense" as any)} />
      </View>
    </View>
  );
}
__OMNI_EOF__
mkdir -p "app/(tabs)"
cat > "app/(tabs)/notes.tsx" << '__OMNI_EOF__'
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import React, { useState } from "react";
import { Alert, KeyboardAvoidingView, Modal, Platform, Pressable, ScrollView, Text, TextInput, View } from "react-native";

import { Note, api } from "@/src/api";
import { IMAGES, NOTE_COLORS } from "@/src/constants";
import { colors, radius, spacing } from "@/src/theme";
import { Chip, Empty, ErrorView, Header, Icon, PillButton, Skeleton, inputStyle, shadow } from "@/src/ui";

const FILTERS = ["All", "Pinned", "Recent"] as const;

export default function Notes() {
  const qc = useQueryClient();
  const [filter, setFilter] = useState<(typeof FILTERS)[number]>("All");
  const [editing, setEditing] = useState<Partial<Note> | null>(null);
  const { data, isLoading, error, refetch } = useQuery({ queryKey: ["notes"], queryFn: () => api<Note[]>("/notes") });

  const done = () => { qc.invalidateQueries({ queryKey: ["notes"] }); setEditing(null); };
  const save = useMutation({
    mutationFn: (n: Partial<Note>) => (n.id ? api(`/notes/${n.id}`, "PUT", n) : api("/notes", "POST", n)),
    onSuccess: done,
    onError: (e: any) => Alert.alert("Could not save", e.message),
  });
  const del = useMutation({ mutationFn: (id: string) => api(`/notes/${id}`, "DELETE"), onSuccess: done });

  const weekAgo = Date.now() - 7 * 864e5;
  const list = (data ?? []).filter((n) => filter === "All" || (filter === "Pinned" ? n.pinned : new Date(n.updated_at).getTime() > weekAgo));

  return (
    <View style={{ flex: 1, backgroundColor: colors.surface }}>
      <Header title="Notes" subtitle="Jot it down before it flies away" />
      <View style={{ flexDirection: "row", gap: spacing.sm, padding: spacing.lg, paddingBottom: 0 }}>
        {FILTERS.map((f) => <Chip key={f} label={f} active={filter === f} onPress={() => setFilter(f)} />)}
      </View>
      <ScrollView contentContainerStyle={{ padding: spacing.xl, paddingBottom: 120, gap: spacing.md }}>
        {isLoading ? <Skeleton h={96} /> : error ? <ErrorView onRetry={refetch} /> :
          list.length === 0 ? <Empty image={IMAGES.notesEmpty} text="Tap + to add your first note" /> :
          list.map((n) => (
            <Pressable key={n.id} onPress={() => setEditing(n)} style={[{ backgroundColor: n.color || colors.surfaceSecondary, borderRadius: radius.lg, padding: spacing.lg, gap: 6 }, shadow]}>
              <View style={{ flexDirection: "row", alignItems: "center", gap: 8 }}>
                <Text style={{ flex: 1, fontSize: 18, fontWeight: "800", color: colors.onSurface }} numberOfLines={1}>{n.title || "Untitled"}</Text>
                {n.pinned ? <Icon name="pin" size={18} color={colors.onSurface} /> : null}
              </View>
              <Text style={{ fontSize: 14, color: colors.onSurfaceSecondary, lineHeight: 20 }} numberOfLines={3}>{n.content}</Text>
            </Pressable>
          ))}
      </ScrollView>

      <Pressable onPress={() => setEditing({ title: "", content: "", pinned: false, color: NOTE_COLORS[0] })}
        style={[{ position: "absolute", right: spacing.xl, bottom: spacing.xl, width: 64, height: 64, borderRadius: 32, backgroundColor: colors.brandPrimary, alignItems: "center", justifyContent: "center" }, shadow]}>
        <Icon name="add" size={32} color={colors.onBrandPrimary} />
      </Pressable>

      <Modal visible={!!editing} animationType="slide" onRequestClose={() => setEditing(null)}>
        <KeyboardAvoidingView behavior={Platform.OS === "ios" ? "padding" : undefined} style={{ flex: 1, backgroundColor: editing?.color || colors.surface, padding: spacing.xl, paddingTop: 56, gap: spacing.md }}>
          <View style={{ flexDirection: "row", justifyContent: "space-between", alignItems: "center" }}>
            <Pressable onPress={() => setEditing(null)}><Icon name="close" size={28} color={colors.onSurface} /></Pressable>
            <Pressable onPress={() => setEditing((e) => ({ ...e, pinned: !e?.pinned }))}>
              <Icon name={editing?.pinned ? "pin" : "pin-outline"} size={26} color={colors.onSurface} />
            </Pressable>
          </View>
          <TextInput value={editing?.title ?? ""} onChangeText={(t) => setEditing((e) => ({ ...e, title: t }))} placeholder="Title" placeholderTextColor={colors.muted}
            style={{ fontSize: 26, fontWeight: "800", color: colors.onSurface }} />
          <TextInput value={editing?.content ?? ""} onChangeText={(t) => setEditing((e) => ({ ...e, content: t }))} placeholder="Start writing…" placeholderTextColor={colors.muted}
            multiline textAlignVertical="top" style={[inputStyle, { flex: 1, backgroundColor: "rgba(255,255,255,0.6)" }]} />
          <View style={{ flexDirection: "row", gap: spacing.md, justifyContent: "center" }}>
            {NOTE_COLORS.map((c) => (
              <Pressable key={c} onPress={() => setEditing((e) => ({ ...e, color: c }))}
                style={{ width: 38, height: 38, borderRadius: 19, backgroundColor: c, borderWidth: editing?.color === c ? 3 : 1.5, borderColor: editing?.color === c ? colors.onSurface : colors.borderStrong }} />
            ))}
          </View>
          <PillButton label="Save note" icon="checkmark" loading={save.isPending} onPress={() => editing && save.mutate(editing)} />
          {editing?.id ? <PillButton label="Delete" variant="danger" icon="trash" onPress={() => Alert.alert("Delete note?", "This can't be undone.", [{ text: "Cancel" }, { text: "Delete", style: "destructive", onPress: () => del.mutate(editing.id!) }])} /> : null}
        </KeyboardAvoidingView>
      </Modal>
    </View>
  );
}
__OMNI_EOF__
mkdir -p "app/(tabs)"
cat > "app/(tabs)/profile.tsx" << '__OMNI_EOF__'
import React from "react";
import { ScrollView, Text, View } from "react-native";

import { useAuth } from "@/src/auth";
import { CURRENCIES } from "@/src/constants";
import { colors, radius, spacing } from "@/src/theme";
import { Chip, Header, IconBox, PillButton, shadow } from "@/src/ui";

export default function Profile() {
  const { user, logout, setCurrency } = useAuth();
  const row = (icon: string, title: string, value: string) => (
    <View style={[{ flexDirection: "row", alignItems: "center", gap: spacing.md, backgroundColor: colors.surfaceSecondary, borderRadius: radius.lg, padding: spacing.md }, shadow]}>
      <IconBox name={icon} size={44} />
      <Text style={{ flex: 1, fontSize: 16, fontWeight: "700", color: colors.onSurface }}>{title}</Text>
      <Text style={{ color: colors.muted }}>{value}</Text>
    </View>
  );
  return (
    <View style={{ flex: 1, backgroundColor: colors.surface }}>
      <Header title="Profile" subtitle="Make OmniTool yours" />
      <ScrollView contentContainerStyle={{ padding: spacing.xl, gap: spacing.lg }}>
        <View style={{ backgroundColor: colors.brandSecondary, borderRadius: radius.lg + 4, padding: spacing.xl, flexDirection: "row", alignItems: "center", gap: spacing.lg }}>
          <IconBox name="person" bg="rgba(255,255,255,0.6)" color={colors.onBrandSecondary} size={64} />
          <View style={{ flex: 1 }}>
            <Text style={{ color: colors.onBrandSecondary, opacity: 0.7, fontWeight: "700" }}>Signed in as</Text>
            <Text style={{ fontSize: 26, fontWeight: "800", color: colors.onBrandSecondary }} numberOfLines={1}>{user?.name}</Text>
          </View>
        </View>

        <Text style={{ fontWeight: "800", color: colors.muted }}>Currency</Text>
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: spacing.sm }}>
          {CURRENCIES.map((c) => <Chip key={c.code} label={`${c.symbol.trim()} ${c.code}`} active={user?.currency === c.code} onPress={() => setCurrency(c.code)} />)}
        </View>

        {row("color-palette", "Theme", "Soft pastel")}
        {row("information-circle", "About", "OmniTool 1.0")}
        <PillButton label="Sign out" variant="soft" icon="log-out" onPress={logout} style={{ marginTop: spacing.md }} />
      </ScrollView>
    </View>
  );
}
__OMNI_EOF__
mkdir -p "app/(tabs)"
cat > "app/(tabs)/tools.tsx" << '__OMNI_EOF__'
import { useRouter } from "expo-router";
import React from "react";
import { Pressable, ScrollView, Text, View } from "react-native";

import { useAuth } from "@/src/auth";
import { TOOLS } from "@/src/tools";
import { colors, radius, spacing } from "@/src/theme";
import { Header, IconBox, shadow } from "@/src/ui";

export default function Tools() {
  const { user } = useAuth();
  const router = useRouter();
  return (
    <View style={{ flex: 1, backgroundColor: colors.surface }}>
      <Header title={`Hi, ${user?.name} 👋`} subtitle="What shall we do today?" />
      <ScrollView contentContainerStyle={{ padding: spacing.xl, paddingBottom: spacing.xxl }}>
        <View style={{ flexDirection: "row", flexWrap: "wrap", justifyContent: "space-between", gap: spacing.md }}>
          {Object.values(TOOLS).map((t) => (
            <Pressable key={t.id} onPress={() => router.push(`/tool/${t.id}` as any)}
              style={({ pressed }) => [{ width: "47.5%", backgroundColor: colors.surfaceSecondary, borderRadius: radius.lg, padding: spacing.lg,
                gap: spacing.md, minHeight: 150, transform: [{ scale: pressed ? 0.97 : 1 }] }, shadow]}>
              <IconBox name={t.icon} bg={t.accent} color={colors.onSurface} size={52} />
              <View>
                <Text style={{ fontSize: 16, fontWeight: "800", color: colors.onSurface }}>{t.title}</Text>
                <Text style={{ fontSize: 13, color: colors.muted, marginTop: 2 }}>{t.desc}</Text>
              </View>
            </Pressable>
          ))}
        </View>
      </ScrollView>
    </View>
  );
}
__OMNI_EOF__
mkdir -p "app"
cat > "app/_layout.tsx" << '__OMNI_EOF__'
import { QueryClientProvider } from "@tanstack/react-query";
import { Stack } from "expo-router";
import { StatusBar } from "expo-status-bar";
import React from "react";

import { AuthProvider } from "@/src/auth";
import { ErrorBoundary } from "@/src/components/error-boundary";
import { queryClient } from "@/src/query-client";
import { colors } from "@/src/theme";

export default function RootLayout() {
  return (
    <ErrorBoundary>
      <QueryClientProvider client={queryClient}>
        <AuthProvider>
          <StatusBar style="dark" />
          <Stack screenOptions={{ headerShown: false, contentStyle: { backgroundColor: colors.surface } }}>
            <Stack.Screen name="expense" options={{ presentation: "modal" }} />
          </Stack>
        </AuthProvider>
      </QueryClientProvider>
    </ErrorBoundary>
  );
}
__OMNI_EOF__
mkdir -p "app"
cat > "app/expense.tsx" << '__OMNI_EOF__'
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { useRouter } from "expo-router";
import React, { useState } from "react";
import { Alert, KeyboardAvoidingView, Platform, ScrollView, Text, TextInput, View } from "react-native";

import { api } from "@/src/api";
import { useAuth } from "@/src/auth";
import { CATEGORIES, symbolOf } from "@/src/constants";
import { colors, spacing } from "@/src/theme";
import { Chip, Header, PillButton, inputStyle } from "@/src/ui";

export default function AddExpense() {
  const router = useRouter();
  const qc = useQueryClient();
  const { user } = useAuth();
  const [title, setTitle] = useState("");
  const [amount, setAmount] = useState("");
  const [category, setCategory] = useState("Food");
  const [kind, setKind] = useState<"expense" | "bill">("expense");
  const [date, setDate] = useState(new Date().toISOString().slice(0, 10));
  const [note, setNote] = useState("");

  const save = useMutation({
    mutationFn: () => api("/expenses", "POST", { title: title.trim(), amount: parseFloat(amount), category, kind, date, note }),
    onSuccess: () => { qc.invalidateQueries({ queryKey: ["expenses"] }); router.back(); },
    onError: (e: any) => Alert.alert("Could not save", e.message),
  });
  const submit = () => {
    if (!title.trim()) return Alert.alert("What was it for?", "Please add a title.");
    if (!(parseFloat(amount) > 0)) return Alert.alert("Amount needed", "Enter an amount greater than 0.");
    if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) return Alert.alert("Date format", "Use YYYY-MM-DD, e.g. 2026-12-01.");
    save.mutate();
  };
  const label = (t: string) => <Text style={{ fontWeight: "800", color: colors.muted }}>{t}</Text>;

  return (
    <KeyboardAvoidingView behavior={Platform.OS === "ios" ? "padding" : undefined} style={{ flex: 1, backgroundColor: colors.surface }}>
      <Header title="Add Expense" onBack={() => router.back()} />
      <ScrollView contentContainerStyle={{ padding: spacing.xl, gap: spacing.md }} keyboardShouldPersistTaps="handled">
        {label("Amount")}
        <View style={{ flexDirection: "row", alignItems: "center", gap: spacing.sm }}>
          <Text style={{ fontSize: 32, fontWeight: "800", color: colors.onSurface }}>{symbolOf(user?.currency ?? "INR").trim()}</Text>
          <TextInput value={amount} onChangeText={setAmount} keyboardType="decimal-pad" placeholder="0" placeholderTextColor={colors.muted}
            style={[inputStyle, { flex: 1, fontSize: 28, fontWeight: "800" }]} />
        </View>
        {label("What was it for?")}
        <TextInput value={title} onChangeText={setTitle} placeholder="e.g. Electricity bill" placeholderTextColor={colors.muted} style={inputStyle} />
        {label("Type")}
        <View style={{ flexDirection: "row", gap: spacing.sm }}>
          <Chip label="Expense" active={kind === "expense"} onPress={() => setKind("expense")} />
          <Chip label="Bill" active={kind === "bill"} onPress={() => setKind("bill")} />
        </View>
        {label("Category")}
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: spacing.sm }}>
          {CATEGORIES.map((c) => <Chip key={c.key} label={c.key} active={category === c.key} onPress={() => setCategory(c.key)} />)}
        </View>
        {label("Date (YYYY-MM-DD)")}
        <TextInput value={date} onChangeText={setDate} placeholder="2026-12-01" placeholderTextColor={colors.muted} style={inputStyle} />
        {label("Note (optional)")}
        <TextInput value={note} onChangeText={setNote} placeholder="Anything to remember" placeholderTextColor={colors.muted} style={inputStyle} />
        <PillButton label="Save" icon="checkmark" loading={save.isPending} onPress={submit} style={{ marginTop: spacing.md }} />
      </ScrollView>
    </KeyboardAvoidingView>
  );
}
__OMNI_EOF__
mkdir -p "app"
cat > "app/index.tsx" << '__OMNI_EOF__'
import { Redirect } from "expo-router";
import React, { useState } from "react";
import { ActivityIndicator, ImageBackground, KeyboardAvoidingView, Platform, StyleSheet, Text, TextInput, View } from "react-native";

import { useAuth } from "@/src/auth";
import { IMAGES } from "@/src/constants";
import { colors, radius, spacing } from "@/src/theme";
import { IconBox, PillButton, inputStyle, shadow } from "@/src/ui";

export default function Welcome() {
  const { user, loading, login } = useAuth();
  const [name, setName] = useState("");
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState("");

  if (loading) return <View style={styles.center}><ActivityIndicator color={colors.brandPrimary} size="large" /></View>;
  if (user) return <Redirect href={"/(tabs)/tools" as any} />;

  const go = async () => {
    if (!name.trim()) return setErr("Please tell us your name first");
    setBusy(true); setErr("");
    try { await login(name.trim()); } catch (e: any) { setErr(e.message); } finally { setBusy(false); }
  };

  return (
    <ImageBackground source={{ uri: IMAGES.welcome }} style={{ flex: 1 }} resizeMode="cover">
      <View style={[StyleSheet.absoluteFill, { backgroundColor: "rgba(30,30,25,0.38)" }]} />
      <KeyboardAvoidingView behavior={Platform.OS === "ios" ? "padding" : undefined} style={styles.center}>
        <View style={[styles.card, shadow]}>
          <IconBox name="sparkles" bg={colors.brandSecondary} color={colors.onBrandSecondary} size={56} />
          <Text style={styles.title}>Hello there! 👋</Text>
          <Text style={styles.sub}>Welcome to OmniTool. What should we call you?</Text>
          <TextInput value={name} onChangeText={(t) => { setName(t); setErr(""); }} placeholder="Your name" placeholderTextColor={colors.muted}
            style={[inputStyle, { fontSize: 18, paddingVertical: 16, alignSelf: "stretch" }]} autoCapitalize="words" returnKeyType="go" onSubmitEditing={go} />
          {err ? <Text style={{ color: colors.onError, fontWeight: "700" }}>{err}</Text> : null}
          <PillButton label="Get Started" icon="arrow-forward" onPress={go} loading={busy} style={{ alignSelf: "stretch" }} />
        </View>
      </KeyboardAvoidingView>
    </ImageBackground>
  );
}

const styles = StyleSheet.create({
  center: { flex: 1, justifyContent: "center", padding: spacing.xl, backgroundColor: "transparent" },
  card: { backgroundColor: colors.surfaceSecondary, borderRadius: radius.lg + 8, padding: spacing.xl + 4, gap: spacing.lg, alignItems: "flex-start" },
  title: { fontSize: 28, fontWeight: "800", color: colors.onSurface },
  sub: { fontSize: 16, color: colors.muted, lineHeight: 22 },
});
__OMNI_EOF__
mkdir -p "app/tool"
cat > "app/tool/[id].tsx" << '__OMNI_EOF__'
import * as DocumentPicker from "expo-document-picker";
import * as ImagePicker from "expo-image-picker";
import { useLocalSearchParams, useRouter } from "expo-router";
import React, { useState } from "react";
import { Image, KeyboardAvoidingView, Platform, Pressable, ScrollView, Text, TextInput, View } from "react-native";

import { FileResult, upload } from "@/src/api";
import { formatSize, saveResult } from "@/src/files";
import { TOOLS } from "@/src/tools";
import { colors, radius, spacing } from "@/src/theme";
import { Header, Icon, IconBox, PillButton, inputStyle, shadow } from "@/src/ui";

type Picked = { uri: string; name?: string; mimeType?: string };

export default function ToolScreen() {
  const { id } = useLocalSearchParams<{ id: string }>();
  const tool = TOOLS[String(id)];
  const router = useRouter();
  const [files, setFiles] = useState<Picked[]>([]);
  const [vals, setVals] = useState<Record<string, string>>({});
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState("");
  const [result, setResult] = useState<FileResult | null>(null);
  if (!tool) return null;

  const pick = async () => {
    setErr("");
    let picked: Picked[] = [];
    if (tool.pick === "pdf") {
      const r = await DocumentPicker.getDocumentAsync({ type: "application/pdf", multiple: !!tool.multi, copyToCacheDirectory: true });
      if (r.canceled) return;
      picked = r.assets.map((a) => ({ uri: a.uri, name: a.name, mimeType: a.mimeType ?? "application/pdf" }));
    } else {
      const r = await ImagePicker.launchImageLibraryAsync({ mediaTypes: [tool.pick === "video" ? "videos" : "images"], allowsMultipleSelection: !!tool.multi, quality: 1 });
      if (r.canceled) return;
      picked = r.assets.map((a) => ({ uri: a.uri, name: a.fileName ?? undefined, mimeType: a.mimeType ?? undefined }));
    }
    setFiles((prev) => (tool.multi ? [...prev, ...picked] : picked));
    setResult(null);
  };

  const run = async () => {
    setErr(""); setResult(null);
    const hasText = !!vals.text?.trim();
    if (tool.optionalFile ? !hasText && files.length === 0 : files.length === 0) return setErr(tool.optionalFile ? "Type some text or add an image" : "Please choose a file first");
    if (tool.id === "merge" && files.length < 2) return setErr("Add at least 2 PDFs to merge");
    for (const f of tool.fields ?? []) if (!tool.optionalFile && !vals[f.key]?.trim()) return setErr(`Please fill in “${f.label}”`);
    setBusy(true);
    try { setResult(await upload<FileResult>(tool.path, files, vals)); }
    catch (e: any) { setErr(e.message); }
    finally { setBusy(false); }
  };

  return (
    <KeyboardAvoidingView behavior={Platform.OS === "ios" ? "padding" : undefined} style={{ flex: 1, backgroundColor: colors.surface }}>
      <Header title={tool.title} subtitle={tool.desc} onBack={() => router.back()} />
      <ScrollView contentContainerStyle={{ padding: spacing.xl, gap: spacing.lg, paddingBottom: 60 }} keyboardShouldPersistTaps="handled">
        {(tool.fields ?? []).map((f) => (
          <View key={f.key} style={{ gap: 6 }}>
            <Text style={{ fontWeight: "800", color: colors.muted }}>{f.label}</Text>
            <TextInput value={vals[f.key] ?? ""} onChangeText={(t) => setVals((v) => ({ ...v, [f.key]: t }))} placeholder={f.placeholder}
              placeholderTextColor={colors.muted} multiline={f.multiline} style={[inputStyle, f.multiline ? { minHeight: 100, textAlignVertical: "top" } : null]} />
          </View>
        ))}

        <Pressable onPress={pick} style={{ borderWidth: 2, borderStyle: "dashed", borderColor: colors.borderStrong, borderRadius: radius.lg, padding: spacing.xl, alignItems: "center", gap: spacing.sm, backgroundColor: colors.surfaceSecondary }}>
          <IconBox name="cloud-upload" bg={tool.accent} color={colors.onSurface} size={56} />
          <Text style={{ fontWeight: "800", fontSize: 16, color: colors.onSurface }}>{tool.pickLabel}</Text>
        </Pressable>

        {files.map((f, i) => (
          <View key={f.uri + i} style={[{ flexDirection: "row", alignItems: "center", gap: spacing.md, backgroundColor: colors.surfaceSecondary, borderRadius: radius.lg, padding: spacing.md }, shadow]}>
            <IconBox name={tool.pick === "pdf" ? "document" : tool.pick === "video" ? "videocam" : "image"} size={40} />
            <Text style={{ flex: 1, color: colors.onSurface, fontWeight: "600" }} numberOfLines={1}>{f.name ?? f.uri.split("/").pop()}</Text>
            <Pressable onPress={() => setFiles((p) => p.filter((_, j) => j !== i))}><Icon name="close-circle" size={26} color={colors.muted} /></Pressable>
          </View>
        ))}

        {err ? <Text style={{ color: colors.onError, backgroundColor: colors.error, padding: spacing.md, borderRadius: radius.md, fontWeight: "700" }}>{err}</Text> : null}
        <PillButton label={busy ? "Working…" : "Go"} icon="flash" onPress={run} loading={busy} />

        {result ? (
          <View style={[{ backgroundColor: colors.surfaceSecondary, borderRadius: radius.lg, padding: spacing.xl, gap: spacing.md, alignItems: "center" }, shadow]}>
            <IconBox name="checkmark-circle" bg={colors.success} color={colors.onSuccess} size={56} />
            <Text style={{ fontSize: 18, fontWeight: "800", color: colors.onSurface }}>All done!</Text>
            <Text style={{ color: colors.muted }}>
              {result.filename} · {formatSize(result.size)}
              {result.saved_percent !== undefined ? ` · ${result.saved_percent > 0 ? `${result.saved_percent}% smaller` : "already well compressed"}` : ""}
            </Text>
            {result.mime.startsWith("image/") ? <Image source={{ uri: `data:${result.mime};base64,${result.data}` }} style={{ width: 240, height: 240 }} /> : null}
            {result.url ? <Text selectable style={{ color: colors.muted, fontSize: 12 }}>Links to: {result.url}</Text> : null}
            {result.text ? <ScrollView style={{ maxHeight: 220, alignSelf: "stretch", backgroundColor: colors.surfaceTertiary, borderRadius: radius.md, padding: spacing.md }} nestedScrollEnabled><Text selectable style={{ color: colors.onSurface, lineHeight: 20 }}>{result.text}</Text></ScrollView> : null}
            <PillButton label={Platform.OS === "web" ? "Download" : "Save / Share"} icon="share-social" onPress={() => saveResult(result)} style={{ alignSelf: "stretch" }} />
          </View>
        ) : null}
      </ScrollView>
    </KeyboardAvoidingView>
  );
}
__OMNI_EOF__
mkdir -p "src"
cat > "src/api.ts" << '__OMNI_EOF__'
import { storage } from "@/src/utils/storage";
import { LocalFile, uploadForm } from "@/src/utils/upload";

export const API = `${process.env.EXPO_PUBLIC_BACKEND_URL}/api`;
export const TOKEN_KEY = "auth_token";

let token: string | null = null;

export async function loadToken() {
  const t = await storage.secureGet(TOKEN_KEY, "");
  token = t ? String(t) : null;
  return token;
}
export async function setToken(t: string | null) {
  token = t;
  if (t) await storage.secureSet(TOKEN_KEY, t);
  else await storage.secureRemove(TOKEN_KEY);
}

async function parse(res: Response) {
  const data = await res.json().catch(() => ({}));
  if (!res.ok) {
    const d = (data as any).detail;
    const msg = typeof d === "string" ? d : Array.isArray(d) ? d[0]?.msg : `Request failed (${res.status})`;
    throw new Error(msg || "Something went wrong");
  }
  return data;
}

export async function api<T = any>(path: string, method = "GET", body?: unknown): Promise<T> {
  const headers: Record<string, string> = { "Content-Type": "application/json" };
  if (token) headers.Authorization = `Bearer ${token}`;
  const res = await fetch(`${API}${path}`, { method, headers, body: body ? JSON.stringify(body) : undefined });
  return parse(res);
}

export async function upload<T = any>(path: string, files: LocalFile[], fields: Record<string, string> = {}): Promise<T> {
  const fileMap: Record<string, LocalFile> = {};
  files.forEach((f, i) => (fileMap[`file${i}`] = f));
  const res = await uploadForm(`${API}${path}`, { files: fileMap, fields, headers: token ? { Authorization: `Bearer ${token}` } : undefined });
  return parse(res);
}

export type FileResult = {
  filename: string; mime: string; size: number; data: string;
  text?: string; pages?: number; saved_percent?: number; original_size?: number; url?: string;
};
export type Note = { id: string; title: string; content: string; pinned: boolean; color: string; updated_at: string };
export type Expense = { id: string; title: string; amount: number; category: string; kind: string; date: string; note: string };
export type User = { id: string; name: string; currency: string };
__OMNI_EOF__
mkdir -p "src"
cat > "src/auth.tsx" << '__OMNI_EOF__'
import React, { createContext, useCallback, useContext, useEffect, useState } from "react";

import { api, loadToken, setToken, type User } from "@/src/api";

type Ctx = {
  user: User | null;
  loading: boolean;
  login: (name: string) => Promise<void>;
  logout: () => Promise<void>;
  setCurrency: (code: string) => Promise<void>;
};

const AuthContext = createContext<Ctx>(null as unknown as Ctx);
export const useAuth = () => useContext(AuthContext);

export function AuthProvider({ children }: { children: React.ReactNode }) {
  const [user, setUser] = useState<User | null>(null);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    (async () => {
      try {
        const t = await loadToken();
        if (t) setUser(await api<User>("/auth/me"));
      } catch {
        await setToken(null);
      } finally {
        setLoading(false);
      }
    })();
  }, []);

  const login = useCallback(async (name: string) => {
    const r = await api<{ token: string; user: User }>("/auth/login", "POST", { name });
    await setToken(r.token);
    setUser(r.user);
  }, []);

  const logout = useCallback(async () => {
    await setToken(null);
    setUser(null);
  }, []);

  const setCurrency = useCallback(async (currency: string) => {
    setUser(await api<User>("/auth/currency", "PUT", { currency }));
  }, []);

  return <AuthContext.Provider value={{ user, loading, login, logout, setCurrency }}>{children}</AuthContext.Provider>;
}
__OMNI_EOF__
mkdir -p "src/components"
cat > "src/components/error-boundary.tsx" << '__OMNI_EOF__'
import React from "react";
import { Text, View } from "react-native";

export class ErrorBoundary extends React.Component<{ children: React.ReactNode }, { error?: Error }> {
  state: { error?: Error } = {};
  static getDerivedStateFromError(error: Error) { return { error }; }
  render() {
    if (this.state.error) {
      return (
        <View style={{ flex: 1, justifyContent: "center", padding: 24, backgroundColor: "#FDFBF7" }}>
          <Text style={{ fontSize: 20, fontWeight: "800", color: "#2B2B28" }}>Oops, something broke</Text>
          <Text style={{ marginTop: 8, color: "#8C8A82" }}>{this.state.error.message}</Text>
        </View>
      );
    }
    return this.props.children;
  }
}
__OMNI_EOF__
mkdir -p "src"
cat > "src/constants.ts" << '__OMNI_EOF__'
import { colors } from "@/src/theme";

export const CURRENCIES = [
  { code: "INR", symbol: "₹", name: "Indian Rupee" },
  { code: "USD", symbol: "$", name: "US Dollar" },
  { code: "EUR", symbol: "€", name: "Euro" },
  { code: "GBP", symbol: "£", name: "British Pound" },
  { code: "JPY", symbol: "¥", name: "Japanese Yen" },
  { code: "AED", symbol: "AED ", name: "UAE Dirham" },
];

export const symbolOf = (c: string) => CURRENCIES.find((x) => x.code === c)?.symbol ?? c + " ";
export const fmt = (n: number, c = "INR") =>
  `${symbolOf(c)}${n.toLocaleString(c === "INR" ? "en-IN" : "en-US", { maximumFractionDigits: 2 })}`;

export const CATEGORIES = [
  { key: "Food", icon: "restaurant", color: "#F4CBB5" },
  { key: "Transport", icon: "car", color: "#B8D4D6" },
  { key: "Bills", icon: "receipt", color: "#EBD494" },
  { key: "Shopping", icon: "bag-handle", color: "#E5A8A4" },
  { key: "Health", icon: "medkit", color: "#A5D1AE" },
  { key: "Other", icon: "ellipsis-horizontal", color: "#D1CFC7" },
];
export const catOf = (k: string) => CATEGORIES.find((c) => c.key === k) ?? CATEGORIES[CATEGORIES.length - 1];

export const NOTE_COLORS = [colors.noteSage, colors.noteRose, colors.noteSky, colors.noteSand, colors.noteLilac];

export const IMAGES = {
  welcome: "https://images.unsplash.com/photo-1671716784499-a3d26826d844?crop=entropy&cs=srgb&fm=jpg&q=85",
  notesEmpty: "https://images.unsplash.com/photo-1695131020187-d3dcdab5016b?crop=entropy&cs=srgb&fm=jpg&q=85",
  expensesEmpty: "https://images.unsplash.com/photo-1629824019366-ffcb6b334634?crop=entropy&cs=srgb&fm=jpg&q=85",
};
__OMNI_EOF__
mkdir -p "src"
cat > "src/files.ts" << '__OMNI_EOF__'
import { File, Paths } from "expo-file-system";
import * as Sharing from "expo-sharing";
import { Platform } from "react-native";

import type { FileResult } from "@/src/api";

export const formatSize = (bytes: number) =>
  bytes > 1024 * 1024 ? `${(bytes / 1024 / 1024).toFixed(2)} MB` : `${Math.max(1, Math.round(bytes / 1024))} KB`;

// Web: download. Phone: share sheet (Save to Files, Drive, WhatsApp...)
export async function saveResult(result: FileResult) {
  if (Platform.OS === "web") {
    const a = (globalThis as any).document.createElement("a");
    a.href = `data:${result.mime};base64,${result.data}`;
    a.download = result.filename;
    a.click();
    return;
  }
  const bytes = Uint8Array.from(atob(result.data), (c) => c.charCodeAt(0));
  const file = new File(Paths.cache, result.filename);
  if (file.exists) file.delete();
  file.create();
  file.write(bytes);
  await Sharing.shareAsync(file.uri, { mimeType: result.mime, dialogTitle: result.filename });
}
__OMNI_EOF__
mkdir -p "src"
cat > "src/query-client.ts" << '__OMNI_EOF__'
import { QueryClient } from "@tanstack/react-query";

export const queryClient = new QueryClient({
  defaultOptions: { queries: { retry: 1, staleTime: 15_000 } },
});
__OMNI_EOF__
mkdir -p "src"
cat > "src/theme.ts" << '__OMNI_EOF__'
// Design tokens (soft pastel, light only)
export const colors = {
  surface: "#FDFBF7", onSurface: "#2B2B28",
  surfaceSecondary: "#FFFFFF", onSurfaceSecondary: "#333330",
  surfaceTertiary: "#F2EFE8", onSurfaceTertiary: "#40403C",
  surfaceInverse: "#2B2B28", onSurfaceInverse: "#F5F5F0",
  muted: "#8C8A82",
  brand: "#B4CBB7", onBrand: "#1E2B21",
  brandPrimary: "#A3BCA6", onBrandPrimary: "#1A241C",
  brandSecondary: "#F4CBB5", onBrandSecondary: "#4A2A1A",
  brandTertiary: "#EAF2EB", onBrandTertiary: "#263B2B",
  success: "#A5D1AE", onSuccess: "#1A3320",
  warning: "#F2D89B", onWarning: "#4D3A15",
  error: "#E5A8A4", onError: "#4D1B17",
  info: "#B8D4D6", onInfo: "#173436",
  border: "#E8E6DF", borderStrong: "#D1CFC7", divider: "#F0EEE9",
  toolPdfAccent: "#F4CBB5", toolQrAccent: "#B8D4D6", toolVideoAccent: "#EBD494",
  noteRose: "#F6D9D5", noteSky: "#D7E8EA", noteSand: "#F5E7C6", noteSage: "#E1EDE2", noteLilac: "#ECE3EE",
};
export type ThemeColors = typeof colors;
export const spacing = { xs: 4, sm: 8, md: 12, lg: 16, xl: 24, xxl: 32, xxxl: 48 };
export const radius = { sm: 6, md: 12, lg: 20, pill: 999 };
__OMNI_EOF__
mkdir -p "src"
cat > "src/tools.ts" << '__OMNI_EOF__'
import { colors } from "@/src/theme";

export type Tool = {
  id: string;
  title: string;
  desc: string;
  icon: string;
  accent: string;
  path: string;
  pick: "pdf" | "image" | "video";
  pickLabel: string;
  multi?: boolean;
  optionalFile?: boolean; // QR: text alone is fine
  fields?: { key: string; label: string; placeholder: string; multiline?: boolean }[];
};

export const TOOLS: Record<string, Tool> = {
  merge: { id: "merge", title: "Merge PDFs", desc: "Join many PDFs into one", icon: "documents", accent: colors.toolPdfAccent,
    path: "/pdf/merge", pick: "pdf", multi: true, pickLabel: "Add PDFs (pick 2 or more)" },
  compress: { id: "compress", title: "Compress PDF", desc: "Make big PDFs smaller", icon: "contract", accent: colors.toolPdfAccent,
    path: "/pdf/compress", pick: "pdf", pickLabel: "Choose a PDF" },
  split: { id: "split", title: "Pick Pages", desc: "Split or keep pages", icon: "cut", accent: colors.toolPdfAccent,
    path: "/pdf/split", pick: "pdf", pickLabel: "Choose a PDF",
    fields: [{ key: "pages", label: "Pages to keep", placeholder: "e.g. 1-3,5" }] },
  images: { id: "images", title: "Images to PDF", desc: "Photos into one PDF", icon: "images", accent: colors.toolPdfAccent,
    path: "/pdf/images-to-pdf", pick: "image", multi: true, pickLabel: "Add images" },
  text: { id: "text", title: "Extract Text", desc: "Copy text out of a PDF", icon: "text", accent: colors.toolPdfAccent,
    path: "/pdf/extract-text", pick: "pdf", pickLabel: "Choose a PDF" },
  translate: { id: "translate", title: "Translate PDF", desc: "Any language you like", icon: "language", accent: colors.toolPdfAccent,
    path: "/pdf/translate", pick: "pdf", pickLabel: "Choose a PDF",
    fields: [{ key: "language", label: "Translate to", placeholder: "e.g. Hindi, Telugu, French" }] },
  qr: { id: "qr", title: "QR Generator", desc: "Text, image or both", icon: "qr-code", accent: colors.toolQrAccent,
    path: "/qr", pick: "image", pickLabel: "Add an image (optional)", optionalFile: true,
    fields: [{ key: "text", label: "Text or link", placeholder: "Type anything…", multiline: true }] },
  video: { id: "video", title: "Video to MP3", desc: "Pull the audio out", icon: "musical-notes", accent: colors.toolVideoAccent,
    path: "/video/to-audio", pick: "video", pickLabel: "Choose a video" },
};
__OMNI_EOF__
mkdir -p "src"
cat > "src/ui.tsx" << '__OMNI_EOF__'
import Ionicons from "@expo/vector-icons/Ionicons";
import React from "react";
import { ActivityIndicator, Image, Pressable, StyleProp, Text, TextStyle, View, ViewStyle } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { colors, radius, spacing } from "@/src/theme";

export const shadow = {
  shadowColor: "#2B2B28", shadowOpacity: 0.08, shadowRadius: 12, shadowOffset: { width: 0, height: 4 }, elevation: 3,
};

export const inputStyle: TextStyle = {
  backgroundColor: colors.surfaceTertiary, borderRadius: radius.lg, paddingHorizontal: spacing.lg,
  paddingVertical: 14, fontSize: 16, color: colors.onSurface, borderWidth: 1.5, borderColor: colors.border,
};

export function Icon({ name, size = 22, color = colors.onBrandTertiary }: { name: string; size?: number; color?: string }) {
  return <Ionicons name={name as any} size={size} color={color} />;
}

export function IconBox({ name, bg = colors.brandTertiary, size = 48, color = colors.onBrandTertiary }:
  { name: string; bg?: string; size?: number; color?: string }) {
  return (
    <View style={{ width: size, height: size, borderRadius: size * 0.32, backgroundColor: bg, alignItems: "center", justifyContent: "center" }}>
      <Icon name={name} size={size * 0.5} color={color} />
    </View>
  );
}

export function PillButton({ label, onPress, icon, loading, disabled, variant = "primary", style }: {
  label: string; onPress: () => void; icon?: string; loading?: boolean; disabled?: boolean;
  variant?: "primary" | "soft" | "danger"; style?: StyleProp<ViewStyle>;
}) {
  const bg = variant === "primary" ? colors.brandPrimary : variant === "danger" ? colors.error : colors.brandTertiary;
  const fg = variant === "primary" ? colors.onBrandPrimary : variant === "danger" ? colors.onError : colors.onBrandTertiary;
  return (
    <Pressable onPress={onPress} disabled={disabled || loading}
      style={({ pressed }) => [{ backgroundColor: bg, height: 56, borderRadius: radius.pill, flexDirection: "row", alignItems: "center",
        justifyContent: "center", gap: 8, paddingHorizontal: 24, opacity: disabled ? 0.5 : 1, transform: [{ scale: pressed ? 0.97 : 1 }] },
        variant === "primary" ? shadow : null, style]}>
      {loading ? <ActivityIndicator color={fg} /> : (<>
        {icon ? <Icon name={icon} size={20} color={fg} /> : null}
        <Text style={{ color: fg, fontSize: 16, fontWeight: "800" }}>{label}</Text>
      </>)}
    </Pressable>
  );
}

export function Chip({ label, active, onPress }: { label: string; active?: boolean; onPress: () => void }) {
  return (
    <Pressable onPress={onPress} style={{ paddingHorizontal: 18, paddingVertical: 10, borderRadius: radius.pill,
      backgroundColor: active ? colors.brandPrimary : colors.surfaceSecondary, borderWidth: 1.5, borderColor: active ? colors.brandPrimary : colors.border }}>
      <Text style={{ fontWeight: "700", color: active ? colors.onBrandPrimary : colors.onSurfaceSecondary }}>{label}</Text>
    </Pressable>
  );
}

// Sticky translucent header (glass look without blurring content)
export function Header({ title, subtitle, right, onBack }: { title: string; subtitle?: string; right?: React.ReactNode; onBack?: () => void }) {
  const insets = useSafeAreaInsets();
  return (
    <View style={{ paddingTop: insets.top + spacing.md, paddingHorizontal: spacing.xl, paddingBottom: spacing.lg,
      backgroundColor: "rgba(253,251,247,0.92)", borderBottomWidth: 1, borderBottomColor: colors.divider, flexDirection: "row", alignItems: "center", gap: 12 }}>
      {onBack ? <Pressable onPress={onBack}><IconBox name="chevron-back" size={40} /></Pressable> : null}
      <View style={{ flex: 1 }}>
        <Text style={{ fontSize: 24, fontWeight: "800", color: colors.onSurface }} numberOfLines={1}>{title}</Text>
        {subtitle ? <Text style={{ fontSize: 14, color: colors.muted, marginTop: 2 }}>{subtitle}</Text> : null}
      </View>
      {right}
    </View>
  );
}

export function ErrorView({ onRetry }: { onRetry: () => void }) {
  return (
    <View style={{ alignItems: "center", padding: spacing.xxl, gap: spacing.lg }}>
      <IconBox name="cloud-offline" bg={colors.error} color={colors.onError} size={64} />
      <Text style={{ fontSize: 16, color: colors.onSurface, textAlign: "center" }}>Something went wrong. Please try again.</Text>
      <PillButton label="Retry" onPress={onRetry} icon="refresh" />
    </View>
  );
}

export function Empty({ image, text }: { image: string; text: string }) {
  return (
    <View style={{ alignItems: "center", padding: spacing.xxl, gap: spacing.lg }}>
      <Image source={{ uri: image }} style={{ width: 180, height: 180, borderRadius: radius.lg }} />
      <Text style={{ fontSize: 16, fontWeight: "700", color: colors.onSurface, textAlign: "center" }}>{text}</Text>
    </View>
  );
}

export function Skeleton({ h = 72, n = 3 }: { h?: number; n?: number }) {
  return (
    <View style={{ gap: spacing.md }}>
      {Array.from({ length: n }).map((_, i) => (
        <View key={i} style={{ height: h, borderRadius: radius.lg, backgroundColor: colors.surfaceTertiary }} />
      ))}
    </View>
  );
}
__OMNI_EOF__
mkdir -p "src/utils"
cat > "src/utils/storage.ts" << '__OMNI_EOF__'
// Small key-value helper. Tokens go to the phone's secure store (localStorage on web).
import * as SecureStore from "expo-secure-store";
import { Platform } from "react-native";

export const storage = {
  async secureGet<T>(key: string, fallback: T): Promise<T | string> {
    try {
      if (Platform.OS === "web") return (globalThis as any).localStorage?.getItem(key) ?? fallback;
      return (await SecureStore.getItemAsync(key)) ?? fallback;
    } catch { return fallback; }
  },
  async secureSet(key: string, value: string) {
    try {
      if (Platform.OS === "web") (globalThis as any).localStorage?.setItem(key, value);
      else await SecureStore.setItemAsync(key, value);
    } catch {}
  },
  async secureRemove(key: string) {
    try {
      if (Platform.OS === "web") (globalThis as any).localStorage?.removeItem(key);
      else await SecureStore.deleteItemAsync(key);
    } catch {}
  },
};
__OMNI_EOF__
mkdir -p "src/utils"
cat > "src/utils/upload.ts" << '__OMNI_EOF__'
// Multipart upload that works on phones and web. Never set Content-Type yourself.
import { fetch as expoFetch } from "expo/fetch";
import { Platform } from "react-native";

export type LocalFile = { uri: string; name?: string; mimeType?: string };
export type UploadOptions = {
  files: Record<string, LocalFile>;
  fields?: Record<string, string>;
  method?: "POST" | "PUT";
  headers?: Record<string, string>;
  signal?: AbortSignal;
};

export const fileNameFor = (f: LocalFile) => f.name || f.uri.split("?")[0].split("/").pop() || "file";

export async function toFormDataPart(file: LocalFile): Promise<Blob> {
  if (Platform.OS === "web") {
    const blob = await (await fetch(file.uri)).blob();
    const type = file.mimeType || blob.type;
    return type && type !== blob.type ? new Blob([blob], { type }) : blob;
  }
  const blob = await (await expoFetch(file.uri)).blob();
  return file.mimeType && file.mimeType !== blob.type ? new Blob([blob], { type: file.mimeType }) : blob;
}

export async function uploadForm(url: string, opts: UploadOptions): Promise<Response> {
  const form = new FormData();
  for (const [k, v] of Object.entries(opts.fields ?? {})) form.append(k, v);
  for (const [field, file] of Object.entries(opts.files)) form.append(field, await toFormDataPart(file), fileNameFor(file));
  const init = { method: opts.method ?? "POST", body: form, headers: opts.headers, signal: opts.signal };
  return Platform.OS === "web" ? fetch(url, init as any) : (expoFetch(url, init as any) as unknown as Promise<Response>);
}
__OMNI_EOF__
cat > "tsconfig.json" << '__OMNI_EOF__'
{
  "extends": "expo/tsconfig.base",
  "compilerOptions": { "strict": true, "paths": { "@/*": ["./*"] } },
  "include": ["**/*.ts", "**/*.tsx", ".expo/types/**/*.ts", "expo-env.d.ts"]
}
__OMNI_EOF__

echo "EXPO_PUBLIC_BACKEND_URL=$BACKEND_URL" > .env
cat > eas.json << EOF
{
  "cli": { "version": ">= 12.0.0", "appVersionSource": "remote" },
  "build": {
    "preview": {
      "distribution": "internal",
      "env": { "EXPO_PUBLIC_BACKEND_URL": "$BACKEND_URL" },
      "android": { "buildType": "apk" }
    },
    "production": {
      "autoIncrement": true,
      "env": { "EXPO_PUBLIC_BACKEND_URL": "$BACKEND_URL" },
      "android": { "buildType": "app-bundle" }
    }
  }
}
EOF

if [ -z "$OMNI_DRY" ]; then
  echo "==> Installing EAS CLI..."
  npm install -g eas-cli || sudo npm install -g eas-cli
  git add -A && git commit -qm "OmniTool app" || true
fi

echo ""
echo "DONE. The app is in: $DIR"
echo "Next:"
echo "  cd $DIR"
echo "  eas login"
echo "  eas build -p android --profile preview"
