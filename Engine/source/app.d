/// Garden Valley game engine.
/// Run with: 'dub'
module app;

import std.stdio;
import std.format;
import std.string;
import bindbc.sdl;
import std.json;
import std.conv : to;
import std.array : split;
import std.file : readText, exists, mkdirRecurse, fileWrite = write;

enum MAP_W = 20;
enum MAP_H = 15;
enum TILE = 32;
enum SRC_TILE = 16;
enum PALETTE_H = 48;
enum NUM_TILES = 9;

enum NUM_LEVELS = 3;
int[MAP_W][MAP_H] ground;
int currentFoodNeeded = 5;
bool editorMode = false;
int selected = 0;
GameObject[] objects;
int[int] foodValue;

enum State { Placing, Survived, Failed, Won }
State state = State.Placing;
int level = 0;

SDL_Renderer* renderer;
SDL_Texture* tileset;
int[MAP_W][MAP_H] tilemap;

/// Draws each tile
void drawTile(int tile, int x, int y, int size) {
    SDL_FRect dest = SDL_FRect(x, y, size, size);
    SDL_FRect src = SDL_FRect(tile * SRC_TILE, 0, SRC_TILE, SRC_TILE);
    SDL_RenderTexture(renderer, tileset, &src, &dest);
}

/// Draws text on the screen
void drawText(string text, float x, float y, float scale = 1) {
    SDL_SetRenderDrawColor(renderer, 255, 255, 255, 255);
    SDL_SetRenderScale(renderer, scale, scale);
    SDL_RenderDebugText(renderer, x / scale, y / scale, text.toStringz());
    SDL_SetRenderScale(renderer, 1, 1);
}

/// Clears the tilemap
void clearMap() {
    for (int y = 0; y < MAP_H; ++y) {
        for (int x = 0; x < MAP_W; ++x) {
            tilemap[y][x] = -1;
        }
    }
}

/// Saves the tilemap to map.txt
void saveMap() {
    File f = File("map.txt", "w");
    for (int y = 0; y < MAP_H; ++y) {
        for (int x = 0; x < MAP_W; ++x) {
            f.write(tilemap[y][x], " ");
        }
        f.writeln();
    }
    f.close();
    writeln("Saved to map.txt");
}


/// Adds up the total food value using rules script
int countFood() {
    int count = 0;
    for (int y = 0; y < MAP_H; ++y) {
        for (int x = 0; x < MAP_W; ++x) {
            if (auto v = tilemap[y][x] in foodValue) {
                count += *v;
            }
        }
    }
    return count;
}

/// Saves the map and locks it, checking if the player survived or failed
void saveAndLock() {
    saveMap();
    writeln("Map is now locked!");
    if (countFood() >= currentFoodNeeded) {
        if (level == NUM_LEVELS - 1) {
            sceneManager.change("results");
        } else {
            state = State.Survived;
        }
    } else {
        state = State.Failed;
    }
}

/// Base class for behaviors attached to a game object
class Component {
    GameObject owner;
    void update(float dt) {}
    void render() {}
}

/// Base class for all game objects
class GameObject {
    string name;
    float x = 0;
    float y = 0;
    bool facingLeft = false;
    Component[] components;

    T add(T : Component)(T c) {
        c.owner = this;
        components ~= c;
        return c;
    }

    void update(float dt) {
        foreach (c; components) {
            c.update(dt);
        }
    }

    void render() {
        foreach (c; components) {
            c.render();
        }
    }
}

/// Component that renders a sprite
class Sprite : Component {
    SDL_Texture* tex;
    int w, h;
    this(SDL_Texture* tex, int w, int h) {
        this.tex = tex;
        this.w = w;
        this.h = h;
    }
    override void render() {
        SDL_FRect dest = SDL_FRect(owner.x - w/2, owner.y - h/2, w, h);
        if (tex is null) {
            return;
        }
        SDL_RenderTextureRotated(renderer, tex, null, &dest, 0, null, owner.facingLeft ? SDL_FLIP_HORIZONTAL : SDL_FLIP_NONE);
    }
}

/// Component that makes the game object follow the mouse
class FollowMouse : Component {
    float speed = 8;
    override void update(float dt) {
        float mx, my;
        SDL_GetMouseState(&mx, &my);
        float diffX = mx - owner.x;
        float diffY = my - owner.y;
        if (diffX < -2) {
            owner.facingLeft = true;
        } else if (diffX > 2) {
            owner.facingLeft = false;
        }
        owner.x += diffX * speed * dt;
        owner.y += diffY * speed * dt;
    }
}

/// Resource manager that loads and caches textures
class ResourceManager {
    private SDL_Texture*[string] textures;
    SDL_Texture* getTexture(string path) {
        if (auto found = path in textures) {
            return *found;
        }
        SDL_Surface* s = SDL_LoadBMP(path.toStringz());
        if (s is null) {
            writeln("Failed to load ", path);
            textures[path] = null;
            return null;
        }
        SDL_SetSurfaceColorKey(s, true, SDL_MapSurfaceRGB(s, 255, 0, 255));
        SDL_Texture* t = SDL_CreateTextureFromSurface(renderer, s);
        SDL_DestroySurface(s);
        SDL_SetTextureScaleMode(t, SDL_SCALEMODE_NEAREST);
        textures[path] = t;
        return t;
    }

    void unloadAll() {
        foreach(t; textures) {
            if (t !is null) {
                SDL_DestroyTexture(t);
            }
        }
        textures.clear();
    }
}

ResourceManager resources;

string levelPath (int n) {
    return format("levels/level%d.json", n+1);
}

/// Loads a level from a JSON file
void loadLevel (int n) {
    foreach (ref row; ground) row[] = -1;
    currentFoodNeeded = 5;
    string path = levelPath(n);
    if (!exists(path)) {
        writeln("Level file not found: ", path);
        return;
    }
    JSONValue j = parseJSON(readText(path));
    currentFoodNeeded = cast(int)j["foodNeeded"].integer;
    auto rows = j["ground"].array;
    for (int y = 0; y < MAP_H && y < rows.length; ++y) {
        auto cols = rows[y].array;
        for (int x = 0; x < MAP_W && x < cols.length; ++x) {
            ground[y][x] = cast(int)cols[x].integer;
        }
    }
    writeln("Loaded ", path);
}

/// Loads food values from script file
void loadScript (string path) {
    foodValue.clear();
    if (!exists(path)) {
        writeln("Script file not found: ", path);
        return;
    }
    foreach (line; readText(path).splitLines()) {
        auto words = line.split();
        if (words.length == 0 || words[0][0] == '#') {
            continue;
        }
        if (words[0] == "food" && words.length >= 3) {
            foodValue[words[1].to!int] = words[2].to!int;
        }
        else {
            writeln("Unknown command in script: ", line);
        }
    }
    writeln("Loaded script: ", path);
}

/// Saves the current level to a JSON file
void saveLevel (int n) {
    JSONValue[] rows;
    for (int y = 0; y < MAP_H; ++y) {
        JSONValue[] cols;
        for (int x = 0; x < MAP_W; ++x) {
            cols ~= JSONValue(ground[y][x]);
        }
        rows ~= JSONValue(cols);
    }
    JSONValue j = parseJSON("{}");
    j["foodNeeded"] = currentFoodNeeded;
    j["ground"] = rows;
    mkdirRecurse("levels");
    fileWrite(levelPath(n), j.toString());
    writeln("Saved ", levelPath(n));
}

/// Base class for scenes
abstract class Scene {
    void onEnter() {}
    void onKey(int key) {}
    void update(float dt) {}
    void render() {}
}

/// Manages switching between scenes
class SceneManager {
    Scene[string] scenes;
    Scene current;
    void add(string name, Scene s) {
        scenes[name] = s;
    }
    void change(string name) {
        current = scenes[name];
        current.onEnter();
    }
}
SceneManager sceneManager;

/// Title scene 
class TitleScene : Scene {
    override void onKey(int key) {
        if (key == SDLK_RETURN) {
            sceneManager.change("garden");
        }
    }
    override void render() {
        drawText("Garden Valley", 112, 150, 4);
        drawText("Press enter to start", 160, 260, 2);
        drawText("Esc = quit", 280, 310);
    }
}

/// Results scene
class ResultsScene : Scene {
    override void onKey(int key) {
        if (key == SDLK_RETURN) {
            sceneManager.change("title");
        }
    }
    override void render() {
        drawText("You won!", 192, 150, 4);
        drawText("You survived all 3 levels. Enter = restart", 216, 230);
    }
}

/// Main game scene and editor where the player places tiles 
class GardenScene : Scene {
    override void onEnter() {
        loadScript("scripts/rules.txt");
        level = 0;
        editorMode = false;
        state = State.Placing;
        clearMap();
        loadLevel(level);
    }
    override void onKey(int key) {
        if (key >= SDLK_1 && key <= SDLK_9) {
            selected = key - SDLK_1;
        }
        if (key == SDLK_S) {
            if (editorMode) {
                saveLevel(level);
            }
            else {
                saveMap();
            }
        }
        if (key == SDLK_E) {
            editorMode = !editorMode;
            clearMap();
            loadLevel(level);
            state = State.Placing;
        }
        if (editorMode) {
            if (key == SDLK_F) {
                foreach (ref row; ground) {
                    row[] = selected;
                }
            }
            if (key == SDLK_UP) {
                currentFoodNeeded++;
            }
            if (key == SDLK_DOWN && currentFoodNeeded > 1) {
                currentFoodNeeded--;
            }
            if (key == SDLK_LEFT && level > 0) {
                level--;
                loadLevel(level);
            }
            if (key == SDLK_RIGHT && level < NUM_LEVELS - 1) {
                level++;
                loadLevel(level);
            }
        }
        if (key == SDLK_RETURN && !editorMode) {
            if (state == State.Placing) {
                saveAndLock();
            } else if (state == State.Failed) {
                state = State.Placing; 
            } else if (state == State.Survived) {
                level++;
                clearMap();
                loadLevel(level);
                state = State.Placing;
            }
        }
    }
    override void update(float dt) {
        float mx, my;
        auto buttons = SDL_GetMouseState(&mx, &my);
        int tx = cast(int)(mx / TILE);
        int ty = cast(int)(my / TILE);
        if (mx >= 0 && my >= 0 && tx < MAP_W && ty < MAP_H) {
            if (editorMode) {
                if (buttons & SDL_BUTTON_LMASK) {
                    ground[ty][tx] = selected;
                }
                if (buttons & SDL_BUTTON_RMASK) {
                    ground[ty][tx] = -1;
                }
            } else if (state == State.Placing) {
                if (buttons & SDL_BUTTON_LMASK) {
                    tilemap[ty][tx] = selected;
                }
                if (buttons & SDL_BUTTON_RMASK) {
                    tilemap[ty][tx] = -1;
                }
            }
        }

        foreach (o; objects) {
            o.update(dt);
        }
    }
    override void render() {
        for (int y = 0; y < MAP_H; ++y) {
            for (int x = 0; x < MAP_W; ++x) {
                if (ground[y][x] >= 0) {
                    drawTile(ground[y][x], x * TILE, y * TILE, TILE);
                }
            }
        }

        for (int y = 0; y < MAP_H; ++y) {
            for (int x = 0; x < MAP_W; ++x) {
                if (tilemap[y][x] >= 0) {
                    drawTile(tilemap[y][x], x * TILE, y * TILE, TILE);
                }
            }
        }

        SDL_SetRenderDrawColor(renderer, 70, 70, 70, 255);
        for (int y = 0; y <= MAP_H; ++y) {
            SDL_RenderLine(renderer, 0, y * TILE, MAP_W * TILE, y * TILE);
        }
        for (int x = 0; x <= MAP_W; ++x) {
            SDL_RenderLine(renderer, x * TILE, 0, x * TILE, MAP_H * TILE);
        }

        foreach (o; objects) {
            o.render();
        }

        for (int i = 0; i < NUM_TILES; ++i) {
            int px = 8 + i * 40;
            int py = MAP_H * TILE + 8;
            drawTile(i, px, py, 32);
            if (i == selected) {
                SDL_FRect box = SDL_FRect(px - 2, py - 2, 36, 36);
                SDL_SetRenderDrawColor(renderer, 255, 255, 255, 255);
                SDL_RenderRect(renderer, &box);
            }
        }

        float hudY = MAP_H * TILE + 8;
        if (editorMode) {
            drawText(format("Editor Mode Level %d Goal %d", level + 1, currentFoodNeeded), 390, hudY);
            drawText("F fill S save Up/Down goal", 390, hudY + 14);
            drawText("Left/Right change level E play", 390, hudY + 28);
        } else {
            drawText(format("Level %d/%d", level + 1, NUM_LEVELS), 390, hudY);
            drawText(format("Food %d/%d", countFood(), currentFoodNeeded), 390, hudY + 14);
            drawText("Enter = lock map E = editor", 390, hudY + 28);
        }

        if (!editorMode && state != State.Placing) {
            SDL_FRect box = SDL_FRect(120, 150, 400, 130);
            SDL_SetRenderDrawColor(renderer, 20, 20, 20, 255);
            SDL_RenderFillRect(renderer, &box);
            SDL_SetRenderDrawColor(renderer, 255, 255, 255, 255);
            SDL_RenderRect(renderer, &box);

            if (state == State.Survived) {
                drawText("You survived!", 150, 175, 3);
                drawText(format("Level %d complete. Enter = next level", level + 1), 150, 235);
            } else if (state == State.Failed) {
                drawText("You starved...", 150, 175, 3);
                drawText("Plant more food. Enter = retry", 150, 235);
            }
        }
    }
}

void main()
{
    loadSDL();
    if (!SDL_Init(SDL_INIT_VIDEO)) {
        writeln("Failed to initialize SDL");
        return;
    }

    SDL_Window* window = SDL_CreateWindow("Garden Valley", MAP_W * TILE, MAP_H * TILE + PALETTE_H, 0);
    renderer = SDL_CreateRenderer(window, null);

    resources = new ResourceManager();
    tileset = resources.getTexture("media/tileset.bmp");
    if (tileset is null) {
        writeln("Failed to load tileset");
        SDL_DestroyRenderer(renderer);
        SDL_DestroyWindow(window);
        SDL_Quit();
        return;
    }
    SDL_Texture* farmerTex = resources.getTexture("media/farmer.bmp");

    auto farmer = new GameObject();
    farmer.name = "Farmer";
    farmer.add(new Sprite(farmerTex, 32, 32));
    farmer.add(new FollowMouse());
    objects = [farmer];

    sceneManager = new SceneManager();
    sceneManager.add("title", new TitleScene());
    sceneManager.add("garden", new GardenScene());
    sceneManager.add("results", new ResultsScene());
    sceneManager.change("title");

    ulong lastTicks = SDL_GetTicks();

    bool running = true;

    while (running) {
        ulong now = SDL_GetTicks();
        float dt = (now - lastTicks) / 1000.0f;
        lastTicks = now;
        SDL_Event e;
        while (SDL_PollEvent(&e)) {
            if (e.type == SDL_EVENT_QUIT) {
                running = false;
            }
            if (e.type == SDL_EVENT_KEY_DOWN) {
                int key = cast(int)e.key.key;
                sceneManager.current.onKey(key);
                if (key == SDLK_ESCAPE) {
                    running = false;
                }
            }
        }

        sceneManager.current.update(dt);

        SDL_SetRenderDrawColor(renderer, 40, 40, 40, 255);
        SDL_RenderClear(renderer);

        sceneManager.current.render();

        SDL_RenderPresent(renderer);
    }

    resources.unloadAll();
    SDL_DestroyRenderer(renderer);
    SDL_DestroyWindow(window);
    SDL_Quit();
}