package org.musicplayer.android.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Equalizer
import androidx.compose.material.icons.filled.LibraryMusic
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.QueueMusic
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.SkipNext
import androidx.compose.material3.Card
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import org.musicplayer.android.PlayerUiSnapshot
import org.musicplayer.android.PlayerViewModel
import org.musicplayer.ffi.ThemeMode

@Composable
fun MusicPlayerApp(viewModel: PlayerViewModel) {
    val ui by viewModel.ui.collectAsState()
    var selectedTab by remember { mutableIntStateOf(0) }

    val colorScheme = when (ui.state.themeMode) {
        ThemeMode.LIGHT -> lightColorScheme(primary = Color(0xFF8B5CF6), secondary = Color(0xFFEC4899))
        ThemeMode.DARK -> darkColorScheme(primary = Color(0xFF8B5CF6), secondary = Color(0xFFEC4899))
        ThemeMode.OLED_BLACK -> darkColorScheme(
            primary = Color(0xFF8B5CF6),
            secondary = Color(0xFFEC4899),
            background = Color.Black,
            surface = Color.Black,
        )
    }

    MaterialTheme(colorScheme = colorScheme) {
        Scaffold(
            bottomBar = {
                Column {
                    if (ui.state.hasTrack) {
                        MiniPlayerBar(ui = ui, viewModel = viewModel)
                    }
                    NavigationBar {
                        NavigationBarItem(
                            selected = selectedTab == 0,
                            onClick = { selectedTab = 0 },
                            icon = { Icon(Icons.Default.LibraryMusic, contentDescription = "Library") },
                            label = { Text("Library") }
                        )
                        NavigationBarItem(
                            selected = selectedTab == 1,
                            onClick = { selectedTab = 1 },
                            icon = { Icon(Icons.Default.QueueMusic, contentDescription = "Playlists") },
                            label = { Text("Playlists") }
                        )
                        NavigationBarItem(
                            selected = selectedTab == 2,
                            onClick = { selectedTab = 2 },
                            icon = { Icon(Icons.Default.Search, contentDescription = "Search") },
                            label = { Text("Search") }
                        )
                        NavigationBarItem(
                            selected = selectedTab == 3,
                            onClick = { selectedTab = 3 },
                            icon = { Icon(Icons.Default.Equalizer, contentDescription = "EQ") },
                            label = { Text("EQ") }
                        )
                        NavigationBarItem(
                            selected = selectedTab == 4,
                            onClick = { selectedTab = 4 },
                            icon = { Icon(Icons.Default.Settings, contentDescription = "Settings") },
                            label = { Text("Settings") }
                        )
                    }
                }
            }
        ) { padding ->
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(padding)
            ) {
                when (selectedTab) {
                    0 -> LibraryTab(ui, viewModel)
                    1 -> PlaylistsTab(ui, viewModel)
                    2 -> SearchTab(viewModel)
                    3 -> EqualizerTab(ui, viewModel)
                    4 -> SettingsTab(ui, viewModel)
                }
            }
        }
    }
}

@Composable
private fun MiniPlayerBar(ui: PlayerUiSnapshot, viewModel: PlayerViewModel) {
    Card(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 6.dp)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = ui.state.currentTitle,
                    style = MaterialTheme.typography.titleSmall,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                Text(
                    text = ui.state.currentArtist,
                    style = MaterialTheme.typography.bodySmall,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
            IconButton(onClick = { viewModel.togglePlayback() }) {
                Icon(
                    imageVector = if (ui.state.playing) Icons.Default.Pause else Icons.Default.PlayArrow,
                    contentDescription = if (ui.state.playing) "Pause" else "Play"
                )
            }
            IconButton(
                onClick = { viewModel.nextTrack() },
                enabled = ui.state.canGoNext
            ) {
                Icon(Icons.Default.SkipNext, contentDescription = "Next")
            }
        }
    }
}

@Composable
private fun LibraryTab(ui: PlayerUiSnapshot, viewModel: PlayerViewModel) {
    if (ui.songs.isEmpty()) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(24.dp),
            verticalArrangement = Arrangement.Center,
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Text("No Music Indexed Yet", style = MaterialTheme.typography.titleMedium)
            Spacer(Modifier.height(8.dp))
            Text(
                "Add a local music folder in Settings (e.g. /storage/emulated/0/Music) to scan your offline library.",
                style = MaterialTheme.typography.bodyMedium
            )
        }
        return
    }

    val songIds = remember(ui.songs) { ui.songs.map { it.id } }
    LazyColumn(modifier = Modifier.fillMaxSize()) {
        itemsIndexed(ui.songs, key = { _, song -> song.id }) { index, song ->
            ListItem(
                headlineContent = { Text(song.title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                supportingContent = { Text("${song.artist} • ${song.format}", maxLines = 1) },
                modifier = Modifier.clickable { viewModel.playTrackList(songIds, index) }
            )
        }
    }
}

@Composable
private fun PlaylistsTab(ui: PlayerUiSnapshot, viewModel: PlayerViewModel) {
    LazyColumn(modifier = Modifier.fillMaxSize()) {
        itemsIndexed(ui.playlists, key = { _, pl -> pl.id }) { _, playlist ->
            ListItem(
                headlineContent = { Text(playlist.name) },
                supportingContent = { Text("${playlist.trackCount} songs") },
                modifier = Modifier.clickable { viewModel.playPlaylist(playlist.id, 0, false) }
            )
        }
    }
}

@Composable
private fun SearchTab(viewModel: PlayerViewModel) {
    var query by remember { mutableStateOf("") }
    val results = remember(query) { viewModel.search(query) }
    val songIds = remember(results) { results.songs.map { it.id } }

    Column(modifier = Modifier.fillMaxSize().padding(12.dp)) {
        OutlinedTextField(
            value = query,
            onValueChange = { query = it },
            label = { Text("Search songs, albums, artists") },
            modifier = Modifier.fillMaxWidth()
        )
        Spacer(Modifier.height(8.dp))
        LazyColumn(modifier = Modifier.fillMaxSize()) {
            itemsIndexed(results.songs, key = { _, song -> song.id }) { index, song ->
                ListItem(
                    headlineContent = { Text(song.title, maxLines = 1) },
                    supportingContent = { Text(song.artist, maxLines = 1) },
                    modifier = Modifier.clickable { viewModel.playTrackList(songIds, index) }
                )
            }
        }
    }
}

@Composable
private fun EqualizerTab(ui: PlayerUiSnapshot, viewModel: PlayerViewModel) {
    LazyColumn(modifier = Modifier.fillMaxSize().padding(16.dp)) {
        item {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text("10-Band Equalizer (${ui.eqState.activeName})", style = MaterialTheme.typography.titleMedium)
                Switch(
                    checked = !ui.eqState.bypassed,
                    onCheckedChange = { enabled -> viewModel.setEqBypass(!enabled) }
                )
            }
            Spacer(Modifier.height(12.dp))
        }
        itemsIndexed(ui.eqState.gains) { index, gain ->
            val hz = ui.eqState.frequencies.getOrNull(index) ?: 0f
            val label = if (hz >= 1000f) "${(hz / 1000f).toInt()}kHz" else "${hz.toInt()}Hz"
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(label, modifier = Modifier.padding(end = 12.dp))
                Slider(
                    value = gain,
                    onValueChange = { viewModel.setEqBandGain(index, it.toDouble()) },
                    valueRange = -12f..12f,
                    enabled = !ui.eqState.bypassed,
                    modifier = Modifier.weight(1f)
                )
            }
        }
    }
}

@Composable
private fun SettingsTab(ui: PlayerUiSnapshot, viewModel: PlayerViewModel) {
    Column(modifier = Modifier.fillMaxSize().padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text("Library", style = MaterialTheme.typography.titleMedium)
        Text("${ui.state.libraryTrackCount} tracks • ${ui.state.libraryAlbumCount} albums • ${ui.state.libraryArtistCount} artists")
        Spacer(Modifier.height(8.dp))
        Text("Theme: ${ui.state.themeMode.name}", style = MaterialTheme.typography.titleMedium)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            ThemeMode.entries.forEach { mode ->
                Card(modifier = Modifier.clickable { viewModel.applyThemeMode(mode) }) {
                    Text(mode.name, modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp))
                }
            }
        }
    }
}
